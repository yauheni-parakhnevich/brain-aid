import Foundation
import TeleprompterCore

final class FakeSession: TranscriptionSession, @unchecked Sendable {
    let messages: AsyncStream<WLKMessage>
    let cont: AsyncStream<WLKMessage>.Continuation
    private let lock = NSLock()
    private var _sent = Data()
    private var _finished = false
    init() { (messages, cont) = AsyncStream.makeStream(of: WLKMessage.self) }
    var sent: Data { lock.lock(); defer { lock.unlock() }; return _sent }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return _finished }
    func send(_ pcm: Data) async throws { lock.withLock { _sent += pcm } }
    func finish() async { lock.withLock { _finished = true } }
    func cancel() { cont.finish() }
}

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var now: Date { lock.lock(); defer { lock.unlock() }; return t }
    func set(_ d: Date) { lock.lock(); t = d; lock.unlock() }
}

func liveTranscriberTests() async {
    await asyncSuite("LiveTranscriber") {
        let t0 = Date(timeIntervalSince1970: 1_796_720_400)
        let clock = FakeClock(t0)
        let sessions = Collector<(LiveTrack, FakeSession)>()
        let updates = Collector<[Utterance]>()
        let deltas = Collector<TextDelta>()
        let lt = LiveTranscriber(
            makeSession: { track in let s = FakeSession(); sessions.add((track, s)); return s },
            clock: { clock.now },
            onUtterances: { updates.add($0) },
            onDelta: { deltas.add($0) })

        let started = LiveEvent(event: "started", folder: "/r/x", micOnly: false,
                                startedAt: "2026-12-08T09:00:00.000Z")
        await lt.handle(.event(started))

        // Under 0.5 s buffered: no session yet. The first full chunk, 5 s in,
        // opens a session anchored at 5 s.
        clock.set(t0.addingTimeInterval(5))
        await lt.handle(.audio(.others, Data(repeating: 1, count: 10_000)))
        expectEqual(sessions.items.count, 0, "nothing sent below one chunk")
        await lt.handle(.audio(.others, Data(repeating: 1, count: 10_000)))
        expectEqual(sessions.items.count, 1)
        expectEqual(sessions.items.first?.0, .others)
        let s1 = sessions.items[0].1
        expectEqual(s1.sent.count, 16_000, "0.5 s chunks; 4000 bytes stay pending")

        s1.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Is it ready?", start: 1, end: 2)], buffer: ""))
        expect(await waitUntil { updates.items.last?.first?.start == 6 }, "line anchored: 5 + 1 s")
        expect(await waitUntil { deltas.items.count == 1 }, "delta emitted")
        expectEqual(deltas.items.first?.text, "Is it ready?")

        // The session drops; the next audio opens a new one anchored at 30 s.
        s1.cont.finish()
        try await Task.sleep(nanoseconds: 300_000_000)   // let the consumer observe the end
        clock.set(t0.addingTimeInterval(30))
        await lt.handle(.audio(.others, Data(repeating: 1, count: 16_000)))   // 4000 + 16000 pending
        expectEqual(sessions.items.count, 2, "reconnected")
        let s2 = sessions.items[1].1
        s2.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Yes.", start: 0.5, end: 1)], buffer: ""))
        expect(await waitUntil { updates.items.last?.count == 2 }, "archive kept + new line")
        expectEqual(updates.items.last?.map(\.text), ["Is it ready?", "Yes."])
        expectEqual(updates.items.last?.last?.start, 30.5)

        // Stop flushes and finishes open sessions.
        await lt.handle(.audio(.others, Data(repeating: 1, count: 100)))
        await lt.handle(.event(LiveEvent(event: "stopped", folder: "/r/x")))
        expect(s2.finished, "session finished on stop")
        // s2 got one 16000 chunk; 4000 + 100 bytes were pending → flushed.
        expectEqual(s2.sent.count, 20_100, "tail flushed on stop")

        // A server without --pcm-input is reported, not silently used.
        let problems = Collector<String>()
        let lt2 = LiveTranscriber(makeSession: { _ in let s = FakeSession(); sessions.add((.you, s)); return s },
                                  clock: { clock.now }, onUtterances: { _ in }, onDelta: { _ in },
                                  onProblem: { problems.add($0) })
        await lt2.handle(.event(started))
        await lt2.handle(.audio(.you, Data(repeating: 0, count: 16_000)))
        sessions.items.last?.1.cont.yield(.config(pcmInput: false))
        expect(await waitUntil { problems.items.count == 1 }, "non-PCM server reported")

        // A new recording clears the transcript.
        await lt.handle(.event(started))
        expect(await waitUntil { updates.items.last?.isEmpty == true }, "reset on started")
    }
}
