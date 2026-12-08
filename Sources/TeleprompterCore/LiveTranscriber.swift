import Foundation

/// Turns hearingaid's live stream into transcript updates. One WLK session
/// per track, opened lazily on that track's first audio and reopened after a
/// drop. Each session is anchored at (now − recording start − buffered
/// audio) when it opens.
public actor LiveTranscriber {
    public typealias SessionFactory = @Sendable (LiveTrack) -> TranscriptionSession

    /// 0.5 s of 16 kHz s16 mono.
    public static let chunkBytes = 16_000
    /// Bytes per second of 16 kHz s16 mono.
    public static let bytesPerSecond = 32_000.0
    /// Audio kept while no session can be opened (backoff): 10 s.
    public static let maxPendingBytes = 320_000
    /// Wait after a session fails or drops before opening another.
    public static let retryDelay: TimeInterval = 2
    /// Unexpected session ends in a row, with no update, before `onProblem`.
    public static let emptyDropLimit = 3
    public static let emptyDropProblem =
        "WhisperLiveKit keeps closing connections without transcribing — see ~/Library/Logs/teleprompter-wlk.log"

    private let makeSession: SessionFactory
    private let clock: @Sendable () -> Date
    private let onUtterances: @Sendable ([Utterance]) -> Void
    private let onDelta: @Sendable (TextDelta) -> Void
    private let onProblem: @Sendable (String) -> Void

    private var startedAt: Date?
    private var transcripts: [LiveTrack: TrackTranscript] = [:]
    private var sessions: [LiveTrack: TranscriptionSession] = [:]
    private var pending: [LiveTrack: Data] = [:]
    /// Folder + startedAt of the current recording. hearingaid replays
    /// `started` to every new subscriber, so a matching one is a reconnect.
    private var recordingID: String?
    /// Tracks whose server reported no --pcm-input: audio is dropped.
    private var nonPCM: Set<LiveTrack> = []
    private var retryAfter: [LiveTrack: Date] = [:]
    /// Sessions we asked to end (finish/readyToStop): no backoff when they close.
    private var finishing: Set<ObjectIdentifier> = []
    private var reported: Set<String> = []
    /// Sessions that have received at least one update.
    private var updated: Set<ObjectIdentifier> = []
    /// Per track: unexpected session ends in a row without any update.
    private var emptyDrops: [LiveTrack: Int] = [:]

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
            pending = [:]
            startedAt = e.startedDate ?? clock()
            let id = "\(e.folder ?? "")|\(e.startedAt ?? "")"
            if id != recordingID {
                recordingID = id
                transcripts = [:]
                resetBackoff()
            }
            publish()
        case .event(let e) where e.event == "stopped":
            await finishAll()
            startedAt = nil
        case .event:
            break
        case .audio(let track, let pcm):
            guard startedAt != nil else { return }      // audio without a recording: ignore
            guard !nonPCM.contains(track) else { return }
            var buf = pending[track, default: Data()]
            buf.append(pcm)
            if buf.count > Self.maxPendingBytes { buf = Data(buf.suffix(Self.maxPendingBytes)) }
            pending[track] = buf
            await sendChunks(track)
        }
    }

    /// The subscriber lost hearingaid: sessions can't continue meaningfully.
    /// The transcript stays; a replayed `started` for the same recording resumes it.
    public func disconnected() {
        closeAll()
        pending = [:]
        startedAt = nil
    }

    /// Clears the non-PCM latch, reconnect backoff and reported problems
    /// (e.g. when WLK has just become ready).
    public func resetBackoff() {
        nonPCM = []
        retryAfter = [:]
        reported = []
        emptyDrops = [:]
    }

    private func sendChunks(_ track: LiveTrack) async {
        while startedAt != nil, !nonPCM.contains(track),
              let buf = pending[track], buf.count >= Self.chunkBytes,
              let session = sessionFor(track) {
            let chunk = Data(buf.prefix(Self.chunkBytes))
            pending[track] = Data(buf.dropFirst(Self.chunkBytes))
            do { try await session.send(chunk) } catch {
                session.cancel()
                sessionEnded(track, session, unexpected: true)
            }
        }
    }

    /// The open session, or a new one; nil while backing off.
    private func sessionFor(_ track: LiveTrack) -> TranscriptionSession? {
        if let s = sessions[track] { return s }
        if let after = retryAfter[track], clock() < after { return nil }
        retryAfter[track] = nil
        let s = makeSession(track)
        sessions[track] = s
        // Pending audio was captured before now: backdate the anchor by it.
        let buffered = Double(pending[track]?.count ?? 0) / Self.bytesPerSecond
        let anchor = startedAt.map { clock().timeIntervalSince($0) - buffered } ?? 0
        transcripts[track, default: TrackTranscript(track: track)].beginSession(anchor: max(0, anchor))
        Task { [weak self] in
            for await message in s.messages {
                await self?.received(message, track: track, from: s)
            }
            await self?.streamClosed(track, s)
        }
        return s
    }

    private func received(_ message: WLKMessage, track: LiveTrack, from s: TranscriptionSession) {
        guard sessions[track] === s else { return }     // stale session
        switch message {
        case .update(let lines, _):
            updated.insert(ObjectIdentifier(s))
            emptyDrops[track] = 0
            guard var t = transcripts[track] else { return }
            let deltas = t.apply(lines)
            transcripts[track] = t
            deltas.forEach(onDelta)
            publish()
        case .readyToStop:
            s.cancel()
            sessionEnded(track, s, unexpected: false)
        case .config(let pcmInput) where !pcmInput:
            // Something on the port that wasn't started with --pcm-input would
            // try to ffmpeg-decode raw PCM and produce nothing. Latch the track
            // so we don't reconnect to it twice a second.
            problem("WhisperLiveKit on this port was not started with --pcm-input — stop it and let Teleprompter launch its own")
            nonPCM.insert(track)
            pending[track] = nil
            s.cancel()
            sessionEnded(track, s, unexpected: false)
        case .error(let why):
            problem("WhisperLiveKit: \(why)")
        default:
            break
        }
    }

    private func streamClosed(_ track: LiveTrack, _ s: TranscriptionSession) {
        let expected = finishing.remove(ObjectIdentifier(s)) != nil
        sessionEnded(track, s, unexpected: !expected)
    }

    private func sessionEnded(_ track: LiveTrack, _ s: TranscriptionSession, unexpected: Bool) {
        guard sessions[track] === s else { return }
        sessions[track] = nil
        finishing.remove(ObjectIdentifier(s))
        let gotUpdate = updated.remove(ObjectIdentifier(s)) != nil
        transcripts[track]?.endSession()
        guard unexpected else { return }
        retryAfter[track] = clock().addingTimeInterval(Self.retryDelay)
        // A server that accepts connections but never transcribes (wrong
        // program on the port, broken model) would otherwise fail silently.
        if !gotUpdate {
            let n = emptyDrops[track, default: 0] + 1
            emptyDrops[track] = n
            if n >= Self.emptyDropLimit { problem(Self.emptyDropProblem) }
        }
    }

    private func problem(_ message: String) {
        guard reported.insert(message).inserted else { return }
        onProblem(message)
    }

    private func finishAll() async {
        for (track, s) in sessions {
            finishing.insert(ObjectIdentifier(s))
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
        finishing = []
        updated = []
    }

    private func publish() {
        let all = transcripts.values.flatMap(\.utterances).sorted { $0.start < $1.start }
        onUtterances(all)
    }
}
