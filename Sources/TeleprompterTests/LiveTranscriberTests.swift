import Foundation
import TeleprompterCore

struct SendFailed: Error {}

final class FakeSession: TranscriptionSession, @unchecked Sendable {
    let messages: AsyncStream<WLKMessage>
    let cont: AsyncStream<WLKMessage>.Continuation
    private let lock = NSLock()
    private var _sent = Data()
    private var _finished = false
    private var _cancelled = false
    /// false: cancel() leaves the stream open, so late (stale) messages can still arrive.
    let finishOnCancel: Bool
    let failSends: Bool
    init(finishOnCancel: Bool = true, failSends: Bool = false) {
        (messages, cont) = AsyncStream.makeStream(of: WLKMessage.self)
        self.finishOnCancel = finishOnCancel
        self.failSends = failSends
    }
    var sent: Data { lock.lock(); defer { lock.unlock() }; return _sent }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return _finished }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    func send(_ pcm: Data) async throws {
        if failSends { throw SendFailed() }
        lock.withLock { _sent += pcm }
    }
    func finish() async { lock.withLock { _finished = true } }
    func cancel() {
        lock.withLock { _cancelled = true }
        if finishOnCancel { cont.finish() }
    }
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
        // opens a session. Its anchor is backdated by the audio already
        // buffered: 20000 bytes pending = 0.625 s, so 5 − 0.625 = 4.375 s.
        clock.set(t0.addingTimeInterval(5))
        await lt.handle(.audio(.others, Data(repeating: 1, count: 10_000)))
        expectEqual(sessions.items.count, 0, "nothing sent below one chunk")
        await lt.handle(.audio(.others, Data(repeating: 1, count: 10_000)))
        expectEqual(sessions.items.count, 1)
        expectEqual(sessions.items.first?.0, .others)
        let s1 = sessions.items[0].1
        expectEqual(s1.sent.count, 16_000, "0.5 s chunks; 4000 bytes stay pending")

        s1.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Is it ready?", start: 1, end: 2)], buffer: ""))
        expect(await waitUntil { updates.items.last?.first?.start == 5.375 }, "line anchored: 4.375 + 1 s")
        expect(await waitUntil { deltas.items.count == 1 }, "delta emitted")
        expectEqual(deltas.items.first?.text, "Is it ready?")
        expectEqual(deltas.items.first?.at, 6.375, "4.375 + end 2 s")

        // The session drops; the next audio (30 s in) opens a new one. Pending at
        // open is 4000 leftover + 16000 = 20000 bytes = 0.625 s → anchor 29.375 s.
        s1.cont.finish()
        try await Task.sleep(nanoseconds: 300_000_000)   // let the consumer observe the end
        clock.set(t0.addingTimeInterval(30))
        await lt.handle(.audio(.others, Data(repeating: 1, count: 16_000)))   // 4000 + 16000 pending
        expectEqual(sessions.items.count, 2, "reconnected")
        let s2 = sessions.items[1].1
        s2.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Yes.", start: 0.5, end: 1)], buffer: ""))
        expect(await waitUntil { updates.items.last?.count == 2 }, "archive kept + new line")
        expectEqual(updates.items.last?.map(\.text), ["Is it ready?", "Yes."])
        expectEqual(updates.items.last?.last?.start, 29.875, "29.375 + 0.5 s")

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

        // The non-PCM latch: no reconnect storm, problem reported once.
        let lt2Sessions = sessions.items.count
        try await Task.sleep(nanoseconds: 200_000_000)
        for i in 1...4 {
            clock.set(t0.addingTimeInterval(Double(10 + 3 * i)))   // well past any backoff
            await lt2.handle(.audio(.you, Data(repeating: 0, count: 16_000)))
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        expectEqual(problems.items.count, 1, "reported once")
        expectEqual(sessions.items.count, lt2Sessions, "no new sessions while latched")
        // resetBackoff (WLK became ready) lifts the latch.
        await lt2.resetBackoff()
        await lt2.handle(.audio(.you, Data(repeating: 0, count: 16_000)))
        expectEqual(sessions.items.count, lt2Sessions + 1, "session reopened after resetBackoff")
        // A different recording also clears the latch.
        sessions.items.last?.1.cont.yield(.config(pcmInput: false))
        expect(await waitUntil { problems.items.count == 2 }, "reported again after reset")
        await lt2.handle(.event(LiveEvent(event: "started", folder: "/r/y", micOnly: false,
                                          startedAt: "2026-12-08T10:00:00.000Z")))
        await lt2.handle(.audio(.you, Data(repeating: 0, count: 16_000)))
        expectEqual(sessions.items.count, lt2Sessions + 2, "new recording clears the latch")

        // The same recording replayed (subscriber reconnect) keeps the transcript.
        await lt.handle(.event(started))
        expectEqual(updates.items.last?.map(\.text), ["Is it ready?", "Yes."], "same recording: kept")
        // A different recording clears it.
        await lt.handle(.event(LiveEvent(event: "started", folder: "/r/z", micOnly: false,
                                         startedAt: "2026-12-08T11:00:00.000Z")))
        expect(await waitUntil { updates.items.last?.isEmpty == true }, "reset on a new recording")
    }
}

struct MissingItem: Error { let index: Int }

/// Collector element, or a thrown failure (instead of crashing the runner).
func item<T>(_ c: Collector<T>, _ i: Int) throws -> T {
    let items = c.items
    guard i < items.count else { throw MissingItem(index: i) }
    return items[i]
}

func liveTranscriberRobustnessTests() async {
    let t0 = Date(timeIntervalSince1970: 1_796_720_400)
    let started = LiveEvent(event: "started", folder: "/r/x", micOnly: false,
                            startedAt: "2026-12-08T09:00:00.000Z")
    let chunk = Data(repeating: 1, count: 16_000)

    await asyncSuite("LiveTranscriber reconnect keeps transcript") {
        let clock = FakeClock(t0)
        let sessions = Collector<FakeSession>()
        let updates = Collector<[Utterance]>()
        let deltas = Collector<TextDelta>()
        let lt = LiveTranscriber(
            makeSession: { _ in let s = FakeSession(finishOnCancel: false); sessions.add(s); return s },
            clock: { clock.now }, onUtterances: { updates.add($0) }, onDelta: { deltas.add($0) })
        await lt.handle(.event(started))
        clock.set(t0.addingTimeInterval(5))
        await lt.handle(.audio(.others, chunk))            // anchor 5 − 16000/32000 = 4.5
        let a = try item(sessions, 0)
        a.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Hello.", start: 1, end: 2)], buffer: ""))
        expect(await waitUntil { updates.items.last?.first?.start == 5.5 }, "4.5 + 1")
        await lt.handle(.audio(.others, Data(repeating: 1, count: 100)))   // pending, lost on disconnect

        // hearingaid drops; the subscriber reconnects and gets `started` replayed.
        await lt.disconnected()
        expect(a.cancelled, "session closed on disconnect")
        await lt.handle(.audio(.others, chunk))
        expectEqual(sessions.items.count, 1, "no audio accepted while disconnected")
        await lt.handle(.event(started))
        expectEqual(updates.items.last?.map(\.text), ["Hello."], "replayed started keeps text")

        clock.set(t0.addingTimeInterval(40))
        await lt.handle(.audio(.others, chunk))            // pending cleared: 16000 → anchor 39.5
        expectEqual(sessions.items.count, 2)
        let b = try item(sessions, 1)
        expectEqual(b.sent.count, 16_000, "pending cleared on disconnect (not 16100)")

        // A late message from the old session is ignored.
        a.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Hello. Stale", start: 1, end: 3)], buffer: ""))
        try await Task.sleep(nanoseconds: 200_000_000)
        expectEqual(deltas.items.map(\.text), ["Hello."], "stale session ignored")

        b.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Again.", start: 0.5, end: 1)], buffer: ""))
        expect(await waitUntil { updates.items.last?.count == 2 }, "new line added")
        expectEqual(updates.items.last?.map(\.text), ["Hello.", "Again."])
        expectEqual(updates.items.last?.last?.start, 40, "39.5 + 0.5")

        // readyToStop: the session is cancelled, its lines archived, and the next
        // audio reopens at once (an expected end, so no backoff).
        b.cont.yield(.readyToStop)
        expect(await waitUntil { b.cancelled }, "cancel on readyToStop")
        await lt.handle(.audio(.others, chunk))
        expectEqual(sessions.items.count, 3, "reopened without backoff")
        let c = try item(sessions, 2)
        c.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Third.", start: 0.5, end: 1)], buffer: ""))
        expect(await waitUntil { updates.items.last?.count == 3 }, "archive kept after readyToStop")
        expectEqual(updates.items.last?.map(\.text), ["Hello.", "Again.", "Third."])
    }

    await asyncSuite("LiveTranscriber backoff after failures") {
        let clock = FakeClock(t0)
        let sessions = Collector<FakeSession>()
        let failNext = Collector<Bool>()
        let updates = Collector<[Utterance]>()
        let lt = LiveTranscriber(
            makeSession: { _ in
                let s = FakeSession(failSends: failNext.items.last ?? false); sessions.add(s); return s
            },
            clock: { clock.now }, onUtterances: { updates.add($0) }, onDelta: { _ in })
        await lt.handle(.event(started))

        // An unexpected drop blocks reopening for 2 s.
        clock.set(t0.addingTimeInterval(10))
        await lt.handle(.audio(.you, chunk))
        let a = try item(sessions, 0)
        a.cont.finish()
        try await Task.sleep(nanoseconds: 300_000_000)
        clock.set(t0.addingTimeInterval(11))
        await lt.handle(.audio(.you, chunk))
        expectEqual(sessions.items.count, 1, "within 2 s of the drop: no new session")
        clock.set(t0.addingTimeInterval(12.5))
        await lt.handle(.audio(.you, chunk))
        expectEqual(sessions.items.count, 2, "after 2 s: reopened")
        let b = try item(sessions, 1)
        expectEqual(b.sent.count, 32_000, "audio buffered during backoff is sent")
        // Anchor: 12.5 − 32000/32000 = 11.5 s.
        b.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Back.", start: 0.5, end: 1)], buffer: ""))
        expect(await waitUntil { updates.items.last?.last?.start == 12 }, "11.5 + 0.5")

        // A send failure cancels the session and backs off too.
        b.cont.finish()
        try await Task.sleep(nanoseconds: 300_000_000)    // drop at 12.5 → retry from 14.5
        failNext.add(true)
        clock.set(t0.addingTimeInterval(20))
        await lt.handle(.audio(.you, chunk))
        expectEqual(sessions.items.count, 3)
        let c = try item(sessions, 2)
        expect(c.cancelled, "failed session cancelled")
        failNext.add(false)
        clock.set(t0.addingTimeInterval(21))
        await lt.handle(.audio(.you, Data(repeating: 1, count: 400_000)))
        expectEqual(sessions.items.count, 3, "within 2 s of the failure: no new session")
        // Buffered audio is capped at 10 s (320000 bytes), oldest dropped.
        clock.set(t0.addingTimeInterval(22.5))
        await lt.handle(.audio(.you, chunk))
        expectEqual(sessions.items.count, 4, "after 2 s: reopened")
        expectEqual(try item(sessions, 3).sent.count, 320_000, "pending capped at 10 s")
    }

    await asyncSuite("LiveTranscriber reports sessions that never transcribe") {
        let clock = FakeClock(t0)
        let sessions = Collector<FakeSession>()
        let problems = Collector<String>()
        let lt = LiveTranscriber(
            makeSession: { _ in let s = FakeSession(); sessions.add(s); return s },
            clock: { clock.now }, onUtterances: { _ in }, onDelta: { _ in },
            onProblem: { problems.add($0) })
        await lt.handle(.event(started))
        var t = 10.0
        /// Opens a session on `track`, optionally sends an update, then drops it.
        func dropSession(_ track: LiveTrack = .others, update: Bool = false) async throws {
            t += 3                                          // past the 2 s retry delay
            clock.set(t0.addingTimeInterval(t))
            let before = sessions.items.count
            await lt.handle(.audio(track, chunk))
            expectEqual(sessions.items.count, before + 1, "session opened")
            let s = try item(sessions, before)
            if update {
                s.cont.yield(.update(lines: [WLKLine(speaker: -2, text: "", start: 0, end: 1)], buffer: ""))
            }
            s.cont.finish()
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        try await dropSession()
        try await dropSession()
        try await dropSession(.you)                         // other track: counted separately
        try await dropSession(update: true)                 // any update resets the count
        try await dropSession()
        try await dropSession()
        expectEqual(problems.items, [], "fewer than 3 empty drops in a row")
        try await dropSession()
        expectEqual(problems.items.count, 1, "3 empty drops in a row reported")
        try await dropSession()
        try await dropSession()
        try await dropSession()
        expectEqual(problems.items.count, 1, "reported once")
        expect(problems.items.first?.contains("WhisperLiveKit") == true)

        // Sessions we end ourselves (recording stop) don't count.
        await lt.resetBackoff()
        for _ in 0..<3 {
            await lt.handle(.event(started))
            t += 3; clock.set(t0.addingTimeInterval(t))
            await lt.handle(.audio(.you, chunk))
            await lt.handle(.event(LiveEvent(event: "stopped", folder: "/r/x")))
            try item(sessions, sessions.items.count - 1).cont.finish()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        expectEqual(problems.items.count, 1, "expected ends not counted")
    }

    await asyncSuite("LiveTranscriber both tracks") {
        let clock = FakeClock(t0)
        let sessions = Collector<(LiveTrack, FakeSession)>()
        let updates = Collector<[Utterance]>()
        let deltas = Collector<TextDelta>()
        let problems = Collector<String>()
        let lt = LiveTranscriber(
            makeSession: { track in let s = FakeSession(); sessions.add((track, s)); return s },
            clock: { clock.now }, onUtterances: { updates.add($0) }, onDelta: { deltas.add($0) },
            onProblem: { problems.add($0) })
        await lt.handle(.event(started))
        clock.set(t0.addingTimeInterval(3))
        await lt.handle(.audio(.you, Data(repeating: 0, count: 10_000)))
        await lt.handle(.audio(.others, Data(repeating: 1, count: 10_000)))
        await lt.handle(.audio(.you, Data(repeating: 0, count: 10_000)))
        await lt.handle(.audio(.others, Data(repeating: 1, count: 10_000)))
        expectEqual(sessions.items.map(\.0), [.you, .others])
        expectEqual(sessions.items.map { $0.1.sent.count }, [16_000, 16_000])
        // Both anchored at 3 − 20000/32000 = 2.375 s.
        try item(sessions, 1).1.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Hi.", start: 0.625, end: 1)], buffer: ""))
        try item(sessions, 0).1.cont.yield(.update(lines: [WLKLine(speaker: 1, text: " Hey.", start: 0.125, end: 0.5)], buffer: ""))
        expect(await waitUntil { updates.items.last?.count == 2 }, "both tracks published")
        expectEqual(updates.items.last?.map(\.track), [.you, .others])
        expectEqual(updates.items.last?.map(\.start), [2.5, 3])
        expectEqual(Set(deltas.items.map(\.track)), [.you, .others])

        // The same problem message is reported once.
        try item(sessions, 0).1.cont.yield(.error("model loading"))
        try item(sessions, 0).1.cont.yield(.error("model loading"))
        try item(sessions, 1).1.cont.yield(.error("model loading"))
        try await Task.sleep(nanoseconds: 200_000_000)
        expectEqual(problems.items, ["WhisperLiveKit: model loading"], "deduplicated")
    }
}
