import Foundation
import TeleprompterCore

private func pgrepFound(_ pattern: String) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-f", pattern]
    p.standardOutput = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit()
    return p.terminationStatus == 0
}

private func fakeBinary(_ dir: String, _ name: String, _ body: String) -> String {
    let path = dir + "/" + name
    try? Data("#!/bin/sh\n\(body)\n".utf8).write(to: URL(fileURLWithPath: path))
    chmod(path, 0o755)
    return path
}

func wlkServiceTests() async {
    suite("WLKService") {
        var c = TeleprompterConfig()
        c.wlkModel = "base.en"; c.wlkPort = 9001
        expectEqual(WLKService.arguments(c),
                    ["--backend", "mlx-whisper", "--model", "base.en", "--language", "en",
                     "--pcm-input", "--host", "127.0.0.1", "--port", "9001"])
        expectEqual((0..<7).map(WLKService.backoff), [2, 4, 8, 16, 30, 30, 30])
    }

    await asyncSuite("WLKService supervision (fake binary)") {
        let dir = NSTemporaryDirectory() + "twlk-\(getpid())"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let marker = "4\(getpid())"          // unique sleep duration to pgrep for
        var c = TeleprompterConfig()
        c.wlkPort = 59871                    // nothing listens here
        let log = URL(fileURLWithPath: dir + "/wlk.log")

        // stop() right after start(): no orphan, whether launch had begun or not.
        c.wlkBinary = fakeBinary(dir, "sleeper", "exec sleep \(marker)")
        let s1 = WLKService(config: c, logURL: log) { _ in }
        s1.start(); s1.stop()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        expect(!pgrepFound("sleep \(marker)"), "no orphan after immediate stop")

        // stop() after the process is up terminates it.
        let s2 = WLKService(config: c, logURL: log) { _ in }
        s2.start()
        expect(await waitUntil(5) { pgrepFound("sleep \(marker)") }, "child running")
        s2.stop()
        expect(await waitUntil(5) { !pgrepFound("sleep \(marker)") }, "child terminated by stop")
        try? await Task.sleep(nanoseconds: 500_000_000)

        // A crashing binary is restarted; the log is appended with separators.
        let log2 = URL(fileURLWithPath: dir + "/crash.log")
        c.wlkBinary = fakeBinary(dir, "crasher", "echo boom; exit 1")
        let s3 = WLKService(config: c, logURL: log2, restartDelay: { _ in 0.1 }) { _ in }
        s3.start()
        func launches() -> Int {
            ((try? String(contentsOf: log2, encoding: .utf8)) ?? "")
                .components(separatedBy: "\n").filter { $0.hasPrefix("--- launch") }.count
        }
        expect(await waitUntil(8) { launches() >= 2 }, "restarted, log has two separators")
        s3.stop()
        let text = (try? String(contentsOf: log2, encoding: .utf8)) ?? ""
        expect(text.components(separatedBy: "boom").count - 1 >= 1, "crash output preserved")
        try? await Task.sleep(nanoseconds: 500_000_000)
    }
}
