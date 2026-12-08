import Foundation
import TeleprompterCore

private func script(_ body: String) throws -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("fakeclaude-\(UUID().uuidString).sh")
    try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
    chmod(url.path, 0o755)
    return url.path
}

func claudeRunnerTests() async {
    await asyncSuite("ClaudeRunner") {
        let req = SuggestionRequest(system: "SYS", input: "hello input", allowedNotes: [])
        expectEqual(ClaudeRunner.arguments(model: "sonnet", system: "SYS"),
                    ["-p", "--model", "sonnet", "--setting-sources", "project", "--strict-mcp-config",
                     "--tools", "", "--no-session-persistence", "--system-prompt", "SYS"])

        // stdin reaches the process; stdout comes back.
        let echo = try script("cat; echo ' ok'")
        let fail = try script("echo 'Not logged in' ; exit 3")
        let slow = try script("exec sleep 30")
        defer { for p in [echo, fail, slow] { try? FileManager.default.removeItem(atPath: p) } }
        let out = try await ClaudeRunner(binary: echo, model: "m").run(req)
        expectEqual(out.trimmingCharacters(in: .whitespacesAndNewlines), "hello input ok")

        // Non-zero exit → error with a stderr/stdout tail.
        do { _ = try await ClaudeRunner(binary: fail, model: "m").run(req); expect(false, "should throw") }
        catch let e as SuggesterError { expectEqual(e, .failed(3, "Not logged in")) }

        // Timeout kills the process.
        let t0 = Date()
        do { _ = try await ClaudeRunner(binary: slow, model: "m", timeout: 0.5).run(req); expect(false, "should time out") }
        catch let e as SuggesterError { expectEqual(e, .timedOut) }
        expect(Date().timeIntervalSince(t0) < 5, "returned promptly")

        // Cancellation kills the process.
        let task = Task { try await ClaudeRunner(binary: slow, model: "m").run(req) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        let r = await task.result
        if case .failure(let e as SuggesterError) = r { expectEqual(e, .cancelled) } else { expect(false, "cancelled") }

        // Cancelled before (or right as) the process launches: no crash, no leftover.
        let early = Task { try await ClaudeRunner(binary: slow, model: "m").run(req) }
        early.cancel()
        if case .failure(let e as SuggesterError) = await early.result { expectEqual(e, .cancelled) }
        else { expect(false, "cancelled early") }

        // A stop from the timer after a normal exit is not a timeout.
        let done = Process()
        done.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        let doneBox = ProcessBox(done)
        try doneBox.launch()
        done.waitUntilExit()
        doneBox.stop(timedOut: true)
        expect(!doneBox.timedOut, "process had already exited: not timed out")

        // A timeout that arrives before launch terminates it right after, and counts.
        let early2 = Process()
        early2.executableURL = URL(fileURLWithPath: "/bin/sleep")
        early2.arguments = ["30"]
        let earlyBox = ProcessBox(early2)
        earlyBox.stop(timedOut: true)
        try earlyBox.launch()
        early2.waitUntilExit()
        expect(earlyBox.timedOut, "terminated at launch: timed out")
        expectEqual(early2.terminationReason, .uncaughtSignal)

        // A cancel stop is never a timeout.
        let cancelled = Process()
        cancelled.executableURL = URL(fileURLWithPath: "/bin/sleep")
        cancelled.arguments = ["30"]
        let cancelBox = ProcessBox(cancelled)
        try cancelBox.launch()
        cancelBox.stop(timedOut: false)
        cancelBox.stop(timedOut: true)
        cancelled.waitUntilExit()
        expect(!cancelBox.timedOut, "cancel first, then timer")

        // Fast normal exits under a short timeout never report a timeout.
        let quick = try script("echo fast")
        defer { try? FileManager.default.removeItem(atPath: quick) }
        for _ in 0..<5 {
            let o = try await ClaudeRunner(binary: quick, model: "m", timeout: 5).run(req)
            expectEqual(o.trimmingCharacters(in: .whitespacesAndNewlines), "fast")
        }

        // Missing binary.
        do { _ = try await ClaudeRunner(binary: "/nope/claude", model: "m").run(req); expect(false, "missing") }
        catch let e as SuggesterError { expectEqual(e, .claudeMissing("/nope/claude")) }
    }
}
