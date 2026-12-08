import Foundation
import TeleprompterCore

/// Each run() blocks until the test releases it; records what it was asked.
final class GatedRunner: SuggestionRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [CheckedContinuation<String, Error>] = []
    private var _inputs: [String] = []
    private var _cancelled = 0
    var inputs: [String] { lock.withLock { _inputs } }
    var cancelled: Int { lock.withLock { _cancelled } }
    var waiting: Int { lock.withLock { gates.count } }

    func run(_ request: SuggestionRequest) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.withLock { _inputs.append(request.input); gates.append(c) }
            }
        } onCancel: {
            lock.withLock {
                _cancelled += 1
                if !gates.isEmpty { gates.removeFirst().resume(throwing: SuggesterError.cancelled) }
            }
        }
    }

    func release(_ output: String) {
        lock.withLock { if !gates.isEmpty { gates.removeFirst().resume(returning: output) } }
    }
}

private func req(_ s: String) -> @Sendable () async -> SuggestionRequest {
    { SuggestionRequest(system: "", input: s, allowedNotes: []) }
}

func suggesterTests() async {
    await asyncSuite("Suggester") {
        let runner = GatedRunner()
        let states = Collector<SuggestionState>()
        let s = Suggester(runner: runner, onState: { states.add($0) })
        let json = #"{"answers":["A"],"questions":[],"facts":[]}"#

        // Auto while busy: collapse into ONE pending, built when it starts.
        let fired1 = Date(timeIntervalSince1970: 1), fired3 = Date(timeIntervalSince1970: 3)
        await s.request(.question("q1"), firedAt: fired1, build: req("r1"))
        expect(await waitUntil { runner.waiting == 1 })
        await s.request(.question("q2"), firedAt: Date(timeIntervalSince1970: 2), build: req("r2"))
        await s.request(.question("q3"), firedAt: fired3, build: req("r3"))
        runner.release(json)
        expect(await waitUntil { runner.waiting == 1 && runner.inputs.count == 2 }, "pending one started")
        expect(states.items.contains { if case .ready(_, .question("q1"), _, fired1) = $0 { return true }; return false },
               "q1's result carries the time q1 fired")
        expectEqual(runner.inputs, ["r1", "r3"], "q2 collapsed into q3")
        runner.release(json)
        expect(await waitUntil {
            if case .ready(_, .question("q3"), _, fired3) = states.items.last { return true }; return false
        }, "the pending call's result carries the time its own trigger fired")

        // Manual pre-empts the running call and drops pending.
        await s.request(.question("q4"), build: req("r4"))
        expect(await waitUntil { runner.waiting == 1 })
        await s.request(.question("q5"), build: req("r5"))
        await s.request(.manual, build: req("m1"))
        expect(await waitUntil { runner.cancelled == 1 && runner.waiting == 1 })
        expectEqual(runner.inputs.last, "m1")
        runner.release(json)
        expect(await waitUntil {
            if case .ready(let sug, .manual, _, _) = states.items.last { return sug.answers == ["A"] }; return false
        }, "manual result shown")
        try await Task.sleep(nanoseconds: 100_000_000)
        expect(!runner.inputs.contains("r5"), "pending auto dropped by manual")
        expect(!states.items.contains { if case .failed = $0 { return true }; return false },
               "a pre-empted call is not reported as a failure")

        // cancel(): stops the running call, drops pending, shows idle, and
        // the next question starts right away.
        await s.request(.question("q6"), build: req("r6"))
        expect(await waitUntil { runner.waiting == 1 })
        await s.request(.question("q7"), build: req("r7"))
        let cancelledBefore = runner.cancelled
        await s.cancel()
        expect(await waitUntil { runner.cancelled == cancelledBefore + 1 && runner.waiting == 0 }, "running call cancelled")
        expectEqual(states.items.last, .idle)
        await s.request(.question("q8"), build: req("r8"))
        expect(await waitUntil { runner.waiting == 1 }, "next question starts, not queued behind the cancelled one")
        expectEqual(runner.inputs.suffix(2), ["r6", "r8"], "pending q7 dropped")
        runner.release(json)
        expect(await waitUntil {
            if case .ready(_, .question("q8"), _, _) = states.items.last { return true }; return false
        })
        try await Task.sleep(nanoseconds: 100_000_000)
        expect(!runner.inputs.contains("r7"), "pending never ran")
        await s.cancel()
        expectEqual(states.items.last, .idle, "cancel when idle just reports idle")

        // Failures surface as .failed.
        final class Failing: SuggestionRunner { func run(_ r: SuggestionRequest) async throws -> String { throw SuggesterError.timedOut } }
        let f = Collector<SuggestionState>()
        let s2 = Suggester(runner: Failing(), onState: { f.add($0) })
        await s2.request(.manual, build: req("x"))
        expect(await waitUntil { f.items.last == .failed("claude took too long") })
    }

    suite("SuggestionLog") {
        let entry = SuggestionLog.entry(trigger: .question("How big?"),
                                        suggestion: Suggestion(answers: ["Three brokers."], questions: ["Who owns it?"],
                                                               facts: [Fact(text: "Kafka 3.6", note: "Tech/kafka.md")]),
                                        elapsed: 125)
        expect(entry.hasPrefix("## [00:02:05] Q: How big?\n"), entry)
        expect(entry.contains("**Answers**\n- Three brokers.\n"))
        expect(entry.contains("**Ask**\n- Who owns it?\n"))
        expect(entry.contains("**Facts**\n- Kafka 3.6 ([[Tech/kafka]])\n"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tplog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        SuggestionLog.append(entry, folder: dir.path)
        SuggestionLog.append(entry, folder: dir.path)
        let text = try String(contentsOf: dir.appendingPathComponent("suggestions.md"), encoding: .utf8)
        expect(text.hasPrefix("# Suggestions\n"), "header written once")
        expectEqual(text.components(separatedBy: "## [00:02:05]").count - 1, 2)

        // Multi-line items stay one list item.
        let multi = SuggestionLog.entry(trigger: .question("Why\nnow?"),
                                        suggestion: Suggestion(answers: ["line1\nline2\r\nline3"], questions: [],
                                                               facts: [Fact(text: "a\n\nb", note: nil)]),
                                        elapsed: 3725)
        expect(multi.hasPrefix("## [01:02:05] Q: Why now?\n"), multi)
        expect(multi.contains("- line1 line2 line3\n"), multi)
        expect(multi.contains("- a b\n"), multi)

        // Concurrent first appends: one header, first, and every entry.
        let dir2 = FileManager.default.temporaryDirectory.appendingPathComponent("tplog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir2) }
        let folder2 = dir2.path
        DispatchQueue.concurrentPerform(iterations: 16) { i in
            SuggestionLog.append("## entry \(i)\n\n", folder: folder2)
        }
        let text2 = try String(contentsOf: dir2.appendingPathComponent("suggestions.md"), encoding: .utf8)
        expect(text2.hasPrefix("# Suggestions\n\n## entry "), "header first")
        expectEqual(text2.components(separatedBy: "# Suggestions").count - 1, 1, "one header")
        expectEqual(text2.components(separatedBy: "## entry ").count - 1, 16, "no entry lost")
        expectEqual(try FileManager.default.contentsOfDirectory(atPath: folder2), ["suggestions.md"], "no temp files left")
    }
}
