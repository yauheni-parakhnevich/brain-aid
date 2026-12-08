import Foundation

public enum WLKState: Equatable, Sendable {
    case starting
    case ready
    case failed(String)
}

/// Owns the WhisperLiveKit server process: start, readiness, restart with
/// backoff, stop on quit. If something already answers on the port (e.g. a
/// `wlk` started by hand), it is used as-is and not supervised.
public final class WLKService: @unchecked Sendable {
    private let config: TeleprompterConfig
    private let onState: @Sendable (WLKState) -> Void
    fileprivate let lock = NSLock()
    private var process: Process?
    private var stopping = false
    fileprivate var failures = 0

    private let logFile: URL
    private let restartDelay: @Sendable (Int) -> TimeInterval

    public static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/teleprompter-wlk.log")
    }

    public init(config: TeleprompterConfig, logURL: URL = WLKService.logURL,
                restartDelay: @escaping @Sendable (Int) -> TimeInterval = { TimeInterval(WLKService.backoff($0)) },
                onState: @escaping @Sendable (WLKState) -> Void) {
        self.config = config
        self.logFile = logURL
        self.restartDelay = restartDelay
        self.onState = onState
    }

    public static func arguments(_ c: TeleprompterConfig) -> [String] {
        ["--backend", c.wlkBackend, "--model", c.wlkModel, "--language", "en",
         "--pcm-input", "--host", "127.0.0.1", "--port", String(c.wlkPort)]
    }

    /// Seconds to wait before restart attempt `n` (0-based).
    public static func backoff(_ n: Int) -> Int { min(30, 2 << min(n, 4)) }

    public func start() {
        Task {
            if await isReady() { onState(.ready); return }
            launch()   // checks `stopping` itself
        }
    }

    public func stop() {
        lock.lock(); stopping = true; let p = process; lock.unlock()
        p?.terminate()
    }

    private func launch() {
        lock.lock(); let halted = stopping; lock.unlock()
        if halted { return }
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
        if !FileManager.default.fileExists(atPath: logFile.path) {
            FileManager.default.createFile(atPath: logFile.path, contents: nil)
        }
        var logHandle: FileHandle?
        if let log = try? FileHandle(forWritingTo: logFile) {
            _ = try? log.seekToEnd()
            let line = "--- launch \(ISO8601DateFormatter().string(from: Date())) \(binary) \(args.joined(separator: " "))\n"
            try? log.write(contentsOf: Data(line.utf8))
            p.standardOutput = log
            p.standardError = log
            logHandle = log
        }
        p.terminationHandler = { [weak self] _ in self?.exited() }
        lock.lock()
        if stopping { lock.unlock(); try? logHandle?.close(); return }
        do { try p.run() } catch {
            lock.unlock()
            try? logHandle?.close()
            onState(.failed("wlk failed to start: \(error)"))
            return
        }
        process = p
        lock.unlock()
        try? logHandle?.close()   // the child has its own copy
        Task { await waitForReady() }
    }

    /// Polls for as long as the process lives: the first launch of a model
    /// downloads it, which can take minutes. If it dies, `exited()` takes over.
    private func waitForReady() async {
        var waited = 0
        while isAlive {
            if await isReady() {
                resetFailures()
                onState(.ready)
                return
            }
            waited += 1
            if waited == 60 { onState(.starting) }   // still loading (e.g. model download)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private var isAlive: Bool {
        lock.lock(); defer { lock.unlock() }
        return process?.isRunning == true && !stopping
    }

    private func exited() {
        lock.lock()
        process = nil
        let stop = stopping
        let n = failures
        failures += 1
        lock.unlock()
        guard !stop else { return }
        let wait = restartDelay(n)
        onState(.failed("wlk exited — restarting in \(Int(wait.rounded(.up)))s (log: \(logFile.path))"))
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(wait * 1000))) { [weak self] in self?.launch() }
    }

    private func isReady() async -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(config.wlkPort)/")!)
        req.timeoutInterval = 1
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}

extension WLKService {
    // Sync helper: NSLock is unavailable from async contexts in Swift 6.
    fileprivate func resetFailures() { lock.lock(); failures = 0; lock.unlock() }
}
