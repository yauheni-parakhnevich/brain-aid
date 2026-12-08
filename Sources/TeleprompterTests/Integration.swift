import Foundation
import TeleprompterCore

/// TELEPROMPTER_INTEGRATION=1 swift run TeleprompterTests
/// Needs `wlk` running on the config port and scripts/fake-recorder.py serving
/// /tmp/fake-hearingaid/audio.sock.
/// Optional: TELEPROMPTER_INTEGRATION_SECONDS (default 25),
/// TELEPROMPTER_INTEGRATION_DUMP=<file> writes the final transcript there.
func integrationTests() async {
    let env = ProcessInfo.processInfo.environment
    guard env["TELEPROMPTER_INTEGRATION"] == "1" else { return }
    await asyncSuite("Integration") {
        let port = TeleprompterConfig().wlkPort
        let updates = Collector<(Date, [Utterance])>()
        let lt = LiveTranscriber(makeSession: { _ in WLKSession(port: port) },
                                 onUtterances: { updates.add((Date(), $0)) }, onDelta: { _ in },
                                 onProblem: { print("integration: problem: \($0)") })
        let sub = AudioSubscriber(socketPath: "/tmp/fake-hearingaid/audio.sock")
        sub.start()
        defer { sub.stop() }
        let seconds = Double(env["TELEPROMPTER_INTEGRATION_SECONDS"] ?? "25") ?? 25
        let t0 = Date()
        let deadline = t0.addingTimeInterval(seconds)
        for await e in sub.events {
            if case .item(let item) = e { await lt.handle(item) }
            if Date() > deadline { break }
        }
        let timed = updates.items
        let history = timed.map(\.1)
        let last = history.last ?? []
        print("integration: \(history.count) updates; \(last.count) utterances; tracks \(Set(last.map(\.track)))")
        for track in Set(last.map(\.track)).sorted(by: { "\($0)" < "\($1)" }) {
            let u = last.filter { $0.track == track }
            print("integration: \(track): \(u.count) utterances, \(u.reduce(0) { $0 + $1.text.count }) chars")
        }
        last.prefix(4).forEach { print("  [\(Int($0.start))s \($0.track)] \($0.text.prefix(80))") }
        expect(!last.isEmpty, "WLK produced text from the fake recorder")
        if let path = env["TELEPROMPTER_INTEGRATION_DUMP"] {
            let text = last.map { "[\(Int($0.start))-\(Int($0.end))s \($0.track)] \($0.text)" }.joined(separator: "\n")
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }

        // Text must never vanish: total committed characters per update never shrink
        // by more than a revision's worth. Catches WLK pruning/re-splitting `lines`,
        // which TrackTranscript (index-matched) would otherwise lose silently.
        let totals = history.map { $0.reduce(0) { $0 + $1.text.count } }
        let drops = zip(totals, totals.dropFirst()).map { $0 - $1 }
        let worstDrop = drops.max() ?? 0
        print("integration: largest drop in committed chars between updates: \(worstDrop)")
        expect(worstDrop < 40, "committed text never shrinks materially — drop \(worstDrop)")
        if worstDrop >= 40, let i = drops.firstIndex(of: worstDrop) {
            for (label, us) in [("before", history[i]), ("after", history[i + 1])] {
                print("integration: --- \(label) (update \(i + (label == "after" ? 1 : 0)), \(totals[i + (label == "after" ? 1 : 0)]) chars)")
                us.forEach { print("    [\($0.start)-\($0.end) \($0.track)] \($0.text)") }
            }
        }

        // Lag: last committed line end vs wall-clock audio position.
        // The fake recorder starts ~1 s after connect.
        let audioPos = Date().timeIntervalSince(t0) - 1
        let lastEnd = last.map(\.end).max() ?? 0
        print("integration: audio at \(Int(audioPos))s, transcript at \(Int(lastEnd))s, lag \(Int(audioPos - lastEnd))s")
        // Lag over the run: at each update, audio position minus newest line end.
        let lags = timed.compactMap { (at, us) -> Double? in
            guard let end = us.map(\.end).max() else { return nil }
            return at.timeIntervalSince(t0) - 1 - end
        }.sorted()
        if !lags.isEmpty {
            let pct = { (p: Double) in lags[min(lags.count - 1, Int(Double(lags.count) * p))] }
            print(String(format: "integration: lag over run — median %.1fs, p90 %.1fs, max %.1fs",
                         pct(0.5), pct(0.9), lags.last!))
        }
    }
}
