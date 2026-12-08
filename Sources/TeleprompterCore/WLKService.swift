import Foundation

public enum WLKState: Equatable, Sendable {
    case starting
    case ready
    case failed(String)
}

/// Owns the WhisperLiveKit server process: start, readiness, restart with
/// backoff, stop on quit.
///
/// The launched child's pid goes to a pidfile. On start, a `wlk` left behind
/// by an earlier run (the app crashed or was killed) is terminated and
/// replaced. A server on the port that we didn't launch (e.g. a `wlk` started
/// by hand) is used as-is but polled; when it stops answering, we launch our
/// own.
public final class WLKService: @unchecked Sendable {
    private let config: TeleprompterConfig
    private let onState: @Sendable (WLKState) -> Void
    private let lock = NSLock()
    private var process: Process?
    private var stopping = false
    private var failures = 0
    /// Supervision work (orphan reaping, readiness and external polls).
    private let queue = DispatchQueue(label: "teleprompter.wlk")

    private let logFile: URL
    private let pidFile: URL
    private let restartDelay: @Sendable (Int) -> TimeInterval
    private let externalPollInterval: TimeInterval
    private let killGrace: TimeInterval

    public static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/teleprompter-wlk.log")
    }

    public static var pidFileURL: URL { TeleprompterConfig.supportDir.appendingPathComponent("wlk.pid") }

    public init(config: TeleprompterConfig, logURL: URL = WLKService.logURL,
                pidFile: URL = WLKService.pidFileURL,
                externalPollInterval: TimeInterval = 5,
                killGrace: TimeInterval = 3,
                restartDelay: @escaping @Sendable (Int) -> TimeInterval = { TimeInterval(WLKService.backoff($0)) },
                onState: @escaping @Sendable (WLKState) -> Void) {
        self.config = config
        self.logFile = logURL
        self.pidFile = pidFile
        self.externalPollInterval = externalPollInterval
        self.killGrace = killGrace
        self.restartDelay = restartDelay
        self.onState = onState
    }

    public static func arguments(_ c: TeleprompterConfig) -> [String] {
        ["--backend", c.wlkBackend, "--model", c.wlkModel, "--language", "en",
         "--pcm-input", "--host", "127.0.0.1", "--port", String(c.wlkPort)]
    }

    /// Seconds to wait before restart attempt `n` (0-based).
    public static func backoff(_ n: Int) -> Int { min(30, 2 << min(n, 4)) }

    /// Whether a process command line (`ps -o command=`) is a `wlk` serving
    /// `c.wlkPort`. `wlk` is a script, so the line usually starts with its
    /// interpreter: `…/bin/python /Users/me/.local/bin/wlk --backend … --port 8765`.
    public static func isWLK(command: String, config c: TeleprompterConfig) -> Bool {
        let words = command.split(separator: " ").map(String.init)
        let name = (TeleprompterConfig.expand(c.wlkBinary) as NSString).lastPathComponent
        guard words.contains(where: { ($0 as NSString).lastPathComponent == name }) else { return false }
        return zip(words, words.dropFirst()).contains { $0 == "--port" && $1 == String(c.wlkPort) }
    }

    public func start() {
        queue.async { [self] in supervise() }
    }

    /// Terminates our child (SIGKILL after `killGrace`) and waits for it, so
    /// nothing is left running when the app quits.
    public func stop() {
        lock.lock(); stopping = true; let p = process; lock.unlock()
        guard let p else { return }
        p.terminate()
        if !Self.wait(timeout: killGrace, until: { !p.isRunning }) {
            kill(p.processIdentifier, SIGKILL)
            _ = Self.wait(timeout: 1, until: { !p.isRunning })
        }
        removePidFile(ifItHolds: p.processIdentifier)
    }

    private var isStopping: Bool { lock.lock(); defer { lock.unlock() }; return stopping }

    /// On `queue`: replace an orphan, adopt an external server, or launch.
    private func supervise() {
        guard !isStopping else { return }
        reapOrphan()
        if isReady(timeout: 1) {
            onState(.ready)
            queue.asyncAfter(deadline: .now() + externalPollInterval) { [self] in pollExternal(misses: 0) }
        } else {
            launch()
        }
    }

    /// A `wlk` from our pidfile that is still alive was launched by an
    /// earlier run of the app that didn't get to stop it.
    private func reapOrphan() {
        defer { try? FileManager.default.removeItem(at: pidFile) }
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
              kill(pid, 0) == 0,
              let command = Self.commandLine(pid), Self.isWLK(command: command, config: config) else { return }
        log("--- terminating orphaned wlk (pid \(pid)) \(ISO8601DateFormatter().string(from: Date()))\n")
        kill(pid, SIGTERM)
        if !Self.wait(timeout: killGrace, until: { Self.isGone(pid) }) {
            kill(pid, SIGKILL)
            _ = Self.wait(timeout: 2, until: { Self.isGone(pid) })
        }
    }

    /// A server we didn't launch: keep checking it. Two missed polls in a
    /// row (a busy server can be slow to answer) and we launch our own.
    private func pollExternal(misses: Int) {
        lock.lock(); let skip = stopping || process != nil; lock.unlock()
        if skip { return }
        let misses = isReady(timeout: 3) ? 0 : misses + 1
        if misses >= 2 {
            onState(.failed("WhisperLiveKit on port \(config.wlkPort) stopped answering — launching our own"))
            supervise()
            return
        }
        queue.asyncAfter(deadline: .now() + externalPollInterval) { [self] in pollExternal(misses: misses) }
    }

    private func launch() {
        guard !isStopping else { return }
        let binary = TeleprompterConfig.expand(config.wlkBinary)
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            onState(.failed("no wlk at \(binary) — uv tool install --python 3.12 \"whisperlivekit[mlx-whisper]\""))
            return
        }
        onState(.starting)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        let args = Self.arguments(config)
        p.arguments = args
        var logHandle: FileHandle?
        if let log = openLog() {
            let line = "--- launch \(ISO8601DateFormatter().string(from: Date())) \(binary) \(args.joined(separator: " "))\n"
            try? log.write(contentsOf: Data(line.utf8))
            p.standardOutput = log
            p.standardError = log
            logHandle = log
        }
        p.terminationHandler = { [weak self] p in self?.exited(p) }
        lock.lock()
        if stopping { lock.unlock(); try? logHandle?.close(); return }
        do { try p.run() } catch {
            lock.unlock()
            try? logHandle?.close()
            onState(.failed("wlk failed to start: \(error)"))
            return
        }
        process = p
        // Under the lock, so stop()/exited() can't remove it before it exists.
        try? Data("\(p.processIdentifier)\n".utf8).write(to: pidFile, options: .atomic)
        lock.unlock()
        try? logHandle?.close()   // the child has its own copy
        pollReady(p, waited: 0)
    }

    /// Polls for as long as `p` lives: the first launch of a model downloads
    /// it, which can take minutes. Ready only counts while `p` is still
    /// running: another server answering on the port while ours dies (e.g.
    /// on a port clash) must not reset the backoff. If `p` exits, `exited`
    /// takes over.
    private func pollReady(_ p: Process, waited: Int) {
        guard isCurrent(p) else { return }
        if isReady(timeout: 1), isCurrent(p) {
            lock.lock(); failures = 0; lock.unlock()
            onState(.ready)
            return
        }
        if waited == 60 { onState(.starting) }   // still loading (e.g. model download)
        queue.asyncAfter(deadline: .now() + 1) { [self] in pollReady(p, waited: waited + 1) }
    }

    private func isCurrent(_ p: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return process === p && p.isRunning && !stopping
    }

    private func exited(_ p: Process) {
        lock.lock()
        guard process === p else { lock.unlock(); return }
        process = nil
        let stop = stopping
        let n = failures
        failures += 1
        lock.unlock()
        removePidFile(ifItHolds: p.processIdentifier)
        guard !stop else { return }
        let wait = restartDelay(n)
        onState(.failed("wlk exited — restarting in \(Int(wait.rounded(.up)))s (log: \(logFile.path))"))
        queue.asyncAfter(deadline: .now() + wait) { [self] in supervise() }
    }

    private func removePidFile(ifItHolds pid: pid_t) {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              text.trimmingCharacters(in: .whitespacesAndNewlines) == String(pid) else { return }
        try? FileManager.default.removeItem(at: pidFile)
    }

    private func log(_ line: String) {
        guard let h = openLog() else { return }
        try? h.write(contentsOf: Data(line.utf8))
        try? h.close()
    }

    /// O_APPEND, not seek-to-end: a child (or an orphan from an earlier run)
    /// writes to the same file through its own descriptor, and a fixed
    /// offset would overwrite its lines or ours.
    private func openLog() -> FileHandle? {
        let fd = open(logFile.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        return fd < 0 ? nil : FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// Blocking: GET / with `timeout`. Runs on `queue`, never the main actor.
    private func isReady(timeout: TimeInterval) -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(config.wlkPort)/")!)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let done = DispatchSemaphore(value: 0)
        let ok = Flag()
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            ok.set((resp as? HTTPURLResponse)?.statusCode == 200)
            done.signal()
        }.resume()
        done.wait()
        return ok.value
    }

    /// `ps -ww -o command= -p <pid>`, or nil if the process is gone.
    static func commandLine(_ pid: pid_t) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-ww", "-o", "command=", "-p", String(pid)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    static func isGone(_ pid: pid_t) -> Bool { kill(pid, 0) != 0 && errno == ESRCH }

    /// Polls `condition` every 50 ms; false on timeout.
    static func wait(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(50_000)
        }
        return condition()
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    func set(_ v: Bool) { lock.lock(); _value = v; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return _value }
}
