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
        let pidFile = URL(fileURLWithPath: dir + "/wlk.pid")   // never the real one

        // stop() right after start(): no orphan, whether launch had begun or not.
        c.wlkBinary = fakeBinary(dir, "sleeper", "exec sleep \(marker)")
        let s1 = WLKService(config: c, logURL: log, pidFile: pidFile) { _ in }
        s1.start(); s1.stop()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        expect(!pgrepFound("sleep \(marker)"), "no orphan after immediate stop")

        // stop() after the process is up terminates it.
        let s2 = WLKService(config: c, logURL: log, pidFile: pidFile) { _ in }
        s2.start()
        expect(await waitUntil(5) { pgrepFound("sleep \(marker)") }, "child running")
        s2.stop()
        expect(await waitUntil(5) { !pgrepFound("sleep \(marker)") }, "child terminated by stop")
        try? await Task.sleep(nanoseconds: 500_000_000)

        // A crashing binary is restarted; the log is appended with separators.
        let log2 = URL(fileURLWithPath: dir + "/crash.log")
        c.wlkBinary = fakeBinary(dir, "crasher", "echo boom; exit 1")
        let attempts = Collector<Int>()
        let s3 = WLKService(config: c, logURL: log2, pidFile: pidFile,
                            restartDelay: { attempts.add($0); return 0.1 }) { _ in }
        s3.start()
        func launches() -> Int {
            ((try? String(contentsOf: log2, encoding: .utf8)) ?? "")
                .components(separatedBy: "\n").filter { $0.hasPrefix("--- launch") }.count
        }
        expect(await waitUntil(8) { launches() >= 3 }, "restarted, log has separators")
        s3.stop()
        expectEqual(Array(attempts.items.prefix(2)), [0, 1], "a child that dies before ready grows the backoff")
        let text = (try? String(contentsOf: log2, encoding: .utf8)) ?? ""
        expect(text.components(separatedBy: "boom").count - 1 >= 1, "crash output preserved")
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    suite("WLKService recognises wlk command lines") {
        let c = TeleprompterConfig()
        let real = "/Users/me/.local/share/uv/tools/whisperlivekit/bin/python /Users/me/.local/bin/wlk --backend mlx-whisper --model small.en --language en --pcm-input --host 127.0.0.1 --port 8765"
        expect(WLKService.isWLK(command: real, config: c), "real wlk")
        expect(!WLKService.isWLK(command: real.replacingOccurrences(of: "8765", with: "8766"), config: c), "other port")
        expect(!WLKService.isWLK(command: "/usr/bin/vim /tmp/wlk.txt --port 8765", config: c), "not wlk")
        expect(!WLKService.isWLK(command: "/bin/sleep 30", config: c), "unrelated")
    }

    await asyncSuite("WLKService replaces an orphaned wlk") {
        let dir = NSTemporaryDirectory() + "twlko-\(getpid())"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var c = TeleprompterConfig()
        c.wlkPort = 59872                    // nothing listens here
        // Keeps its name on the command line (no exec), like the real script.
        c.wlkBinary = fakeBinary(dir, "wlk", "while :; do sleep 1; done")
        let log = URL(fileURLWithPath: dir + "/wlk.log")
        let pidFile = URL(fileURLWithPath: dir + "/wlk.pid")

        // A wlk left by a killed app: reparented, still serving our port.
        let args = WLKService.arguments(c).joined(separator: " ")
        let orphan = spawnDetached("\(c.wlkBinary) \(args)")
        expect(orphan > 0 && kill(orphan, 0) == 0, "orphan running")
        // An unrelated live process in a stale pidfile must survive.
        let bystander = spawnDetached("sleep 30")
        try Data("\(bystander)\n".utf8).write(to: pidFile)
        let s0 = WLKService(config: c, logURL: log, pidFile: pidFile, killGrace: 1) { _ in }
        s0.start()
        expect(await waitUntil(5) { readPid(pidFile).map { $0 != bystander } ?? false }, "own child launched")
        s0.stop()
        expect(kill(bystander, 0) == 0, "unrelated process left alone")
        kill(bystander, SIGKILL)

        try Data("\(orphan)\n".utf8).write(to: pidFile)
        let states = Collector<WLKState>()
        let s = WLKService(config: c, logURL: log, pidFile: pidFile, killGrace: 1) { states.add($0) }
        s.start()
        expect(await waitUntil(5) { kill(orphan, 0) != 0 }, "orphan terminated")
        expect(await waitUntil(5) { (readPid(pidFile) ?? orphan) != orphan }, "pidfile holds the new child")
        let child = readPid(pidFile) ?? -1
        expect(child > 0 && kill(child, 0) == 0, "new child running")
        expect(((try? String(contentsOf: log, encoding: .utf8)) ?? "").contains("orphaned wlk (pid \(orphan))"), "logged")
        s.stop()
        expect(await waitUntil(3) { kill(child, 0) != 0 }, "child stopped")
        expect(!FileManager.default.fileExists(atPath: pidFile.path), "pidfile removed on stop")
        if kill(orphan, 0) == 0 { kill(orphan, SIGKILL) }
    }

    await asyncSuite("WLKService watches an external server") {
        let dir = NSTemporaryDirectory() + "twlke-\(getpid())"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        // Port 0: the OS picks a free one, so overlapping test runs don't clash.
        guard let server = FakeHTTPServer(port: 0) else { expect(false, "listen"); return }
        var c = TeleprompterConfig()
        c.wlkPort = Int(server.port)
        c.wlkBinary = fakeBinary(dir, "wlk", "while :; do sleep 1; done")
        let log = URL(fileURLWithPath: dir + "/wlk.log")
        let pidFile = URL(fileURLWithPath: dir + "/wlk.pid")
        let states = Collector<WLKState>()
        let s = WLKService(config: c, logURL: log, pidFile: pidFile, externalPollInterval: 0.2,
                           restartDelay: { _ in 0.1 }) { states.add($0) }
        s.start()
        expect(await waitUntil(3) { states.items.contains(.ready) }, "external server used")
        try await Task.sleep(nanoseconds: 700_000_000)
        expect(!FileManager.default.fileExists(atPath: log.path), "nothing launched while it answers")
        server.close()
        expect(await waitUntil(5) { FileManager.default.fileExists(atPath: log.path) }, "launched our own when it went away")
        expect(states.items.contains { if case .failed = $0 { true } else { false } }, "reported")
        expect(await waitUntil(3) { readPid(pidFile) != nil }, "own child has a pidfile")
        let child = readPid(pidFile) ?? -1
        s.stop()
        expect(await waitUntil(3) { kill(child, 0) != 0 }, "child stopped")
    }
}

/// Runs `command` in the background via sh, so its parent is launchd (like
/// an orphan of a killed app). Returns its pid.
private func spawnDetached(_ command: String) -> pid_t {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", "\(command) >/dev/null 2>&1 & echo $!"]
    let out = Pipe()
    p.standardOutput = out
    try? p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return pid_t(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
}

private func readPid(_ url: URL) -> pid_t? {
    (try? String(contentsOf: url, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
}

/// Answers every HTTP request on 127.0.0.1:port with 200.
final class FakeHTTPServer: @unchecked Sendable {
    private let fd: Int32
    /// The bound port (the OS-assigned one when initialised with 0).
    let port: UInt16

    init?(port: UInt16) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0, listen(fd, 8) == 0 else { Darwin.close(fd); return nil }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        guard named == 0 else { Darwin.close(fd); return nil }
        self.port = UInt16(bigEndian: bound.sin_port)
        self.fd = fd
        let t = Thread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                var buf = [UInt8](repeating: 0, count: 4096)
                _ = read(c, &buf, buf.count)
                var on: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                _ = UnixSocket.writeAll(c, Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8))
                Darwin.close(c)
            }
        }
        t.start()
    }

    func close() { shutdown(fd, SHUT_RDWR); Darwin.close(fd) }
}
