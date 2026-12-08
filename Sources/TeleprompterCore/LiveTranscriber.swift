import Foundation

/// Turns hearingaid's live stream into transcript updates. One WLK session
/// per track, opened lazily on that track's first audio and reopened after a
/// drop. Each session is anchored at (now − recording start) when it opens.
public actor LiveTranscriber {
    public typealias SessionFactory = @Sendable (LiveTrack) -> TranscriptionSession

    /// 0.5 s of 16 kHz s16 mono.
    public static let chunkBytes = 16_000

    private let makeSession: SessionFactory
    private let clock: @Sendable () -> Date
    private let onUtterances: @Sendable ([Utterance]) -> Void
    private let onDelta: @Sendable (TextDelta) -> Void
    private let onProblem: @Sendable (String) -> Void

    private var startedAt: Date?
    private var transcripts: [LiveTrack: TrackTranscript] = [:]
    private var sessions: [LiveTrack: TranscriptionSession] = [:]
    private var pending: [LiveTrack: Data] = [:]

    public init(makeSession: @escaping SessionFactory,
                clock: @escaping @Sendable () -> Date = { Date() },
                onUtterances: @escaping @Sendable ([Utterance]) -> Void,
                onDelta: @escaping @Sendable (TextDelta) -> Void,
                onProblem: @escaping @Sendable (String) -> Void = { _ in }) {
        self.makeSession = makeSession
        self.clock = clock
        self.onUtterances = onUtterances
        self.onDelta = onDelta
        self.onProblem = onProblem
    }

    public func handle(_ item: LiveFrameDecoder.Item) async {
        switch item {
        case .event(let e) where e.event == "started":
            closeAll()
            startedAt = e.startedDate ?? clock()
            transcripts = [:]
            pending = [:]
            publish()
        case .event(let e) where e.event == "stopped":
            await finishAll()
            startedAt = nil
        case .event:
            break
        case .audio(let track, let pcm):
            guard startedAt != nil else { return }      // audio without a recording: ignore
            pending[track, default: Data()].append(pcm)
            await sendChunks(track)
        }
    }

    /// The subscriber lost hearingaid: sessions can't continue meaningfully.
    public func disconnected() {
        closeAll()
        startedAt = nil
    }

    private func sendChunks(_ track: LiveTrack) async {
        while let buf = pending[track], buf.count >= Self.chunkBytes {
            let session = sessionFor(track)
            let chunk = Data(buf.prefix(Self.chunkBytes))
            pending[track] = Data(buf.dropFirst(Self.chunkBytes))
            do { try await session.send(chunk) } catch { sessionEnded(track, session) }
        }
    }

    private func sessionFor(_ track: LiveTrack) -> TranscriptionSession {
        if let s = sessions[track] { return s }
        let s = makeSession(track)
        sessions[track] = s
        let anchor = startedAt.map { clock().timeIntervalSince($0) } ?? 0
        transcripts[track, default: TrackTranscript(track: track)].beginSession(anchor: max(0, anchor))
        Task { [weak self] in
            for await message in s.messages {
                await self?.received(message, track: track, from: s)
            }
            await self?.sessionEnded(track, s)
        }
        return s
    }

    private func received(_ message: WLKMessage, track: LiveTrack, from s: TranscriptionSession) {
        guard sessions[track] === s else { return }     // stale session
        switch message {
        case .update(let lines, _):
            guard var t = transcripts[track] else { return }
            let deltas = t.apply(lines)
            transcripts[track] = t
            deltas.forEach(onDelta)
            publish()
        case .readyToStop:
            s.cancel()
        case .config(let pcmInput) where !pcmInput:
            // Something on the port that wasn't started with --pcm-input would
            // try to ffmpeg-decode raw PCM and produce nothing.
            onProblem("WhisperLiveKit on this port was not started with --pcm-input — stop it and let Teleprompter launch its own")
            s.cancel()
        case .error(let why):
            onProblem("WhisperLiveKit: \(why)")
        default:
            break
        }
    }

    private func sessionEnded(_ track: LiveTrack, _ s: TranscriptionSession) {
        guard sessions[track] === s else { return }
        sessions[track] = nil
        transcripts[track]?.endSession()
    }

    private func finishAll() async {
        for (track, s) in sessions {
            if let tail = pending[track], !tail.isEmpty { try? await s.send(tail) }
            await s.finish()
        }
        pending = [:]
        // Sessions stay registered until WLK sends ready_to_stop or closes,
        // so the final lines still arrive.
    }

    private func closeAll() {
        for (track, s) in sessions {
            s.cancel()
            transcripts[track]?.endSession()
        }
        sessions = [:]
    }

    private func publish() {
        let all = transcripts.values.flatMap(\.utterances).sorted { $0.start < $1.start }
        onUtterances(all)
    }
}
