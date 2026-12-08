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

    public static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/teleprompter-wlk.log")
    }

    public init(config: TeleprompterConfig, onState: @escaping @Sendable (WLKState) -> Void) {
        self.config = config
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
            launch()
        }
    }

    public func stop() {
        lock.lock(); stopping = true; let p = process; lock.unlock()
        p?.terminate()
    }

    private func launch() {
        let binary = TeleprompterConfig.expand(config.wlkBinary)
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            onState(.failed("no wlk at \(binary) — uv tool install --python 3.12 \"whisperlivekit[mlx-whisper]\""))
            return
        }
        onState(.starting)
        FileManager.default.createFile(atPath: Self.logURL.path, contents: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = Self.arguments(config)
        if let log = try? FileHandle(forWritingTo: Self.logURL) {
            p.standardOutput = log
            p.standardError = log
        }
        p.terminationHandler = { [weak self] _ in self?.exited() }
        do { try p.run() } catch {
            onState(.failed("wlk failed to start: \(error)"))
            return
        }
        lock.lock(); process = p; lock.unlock()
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
        let wait = Self.backoff(n)
        onState(.failed("wlk exited — restarting in \(wait)s (log: \(Self.logURL.path))"))
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(wait)) { [weak self] in self?.launch() }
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
