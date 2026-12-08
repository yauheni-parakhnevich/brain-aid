import Foundation

public enum SuggesterError: Error, Equatable, CustomStringConvertible {
    case claudeMissing(String)
    case failed(Int32, String)
    case timedOut
    case cancelled

    public var description: String {
        switch self {
        case .claudeMissing(let p): "no claude at \(p) — set \"claudeBinary\" in config.json"
        case .failed(let code, let tail): "claude exited \(code): \(tail)"
        case .timedOut: "claude took too long"
        case .cancelled: "cancelled"
        }
    }
}

public protocol SuggestionRunner: Sendable {
    func run(_ request: SuggestionRequest) async throws -> String
}

/// Runs `claude -p` once: no tools, no MCP, none of the user's hooks or
/// plugins (same flags as hearingaid's Summarizer), cwd in a temp dir so no
/// project settings apply. Input via a temp file on stdin.
public final class ClaudeRunner: SuggestionRunner, @unchecked Sendable {
    private let binary: String
    private let model: String
    private let timeout: TimeInterval

    public init(binary: String, model: String, timeout: TimeInterval = 30) {
        self.binary = TeleprompterConfig.expand(binary)
        self.model = model
        self.timeout = timeout
    }

    public static func arguments(model: String, system: String) -> [String] {
        ["-p", "--model", model, "--setting-sources", "project", "--strict-mcp-config",
         "--tools", "", "--no-session-persistence", "--system-prompt", system]
    }

    public func run(_ request: SuggestionRequest) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: binary) else { throw SuggesterError.claudeMissing(binary) }
        if Task.isCancelled { throw SuggesterError.cancelled }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("tp-claude-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let inURL = work.appendingPathComponent("in.md"), outURL = work.appendingPathComponent("out.txt"),
            errURL = work.appendingPathComponent("err.txt")
        try request.input.write(to: inURL, atomically: true, encoding: .utf8)
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = Self.arguments(model: model, system: request.system)
        p.currentDirectoryURL = work
        p.standardInput = try FileHandle(forReadingFrom: inURL)
        p.standardOutput = try FileHandle(forWritingTo: outURL)
        p.standardError = try FileHandle(forWritingTo: errURL)

        let box = ProcessBox(p)
        let timer = Task { [timeout] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { box.stop(timedOut: true) }
        }
        defer { timer.cancel() }

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int32, Error>) in
                p.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
                do { try box.launch() } catch { p.terminationHandler = nil; cont.resume(throwing: error) }
            }
        } onCancel: {
            box.stop(timedOut: false)
        }
        // The process has exited; a timer firing now must not mark it timed out.
        timer.cancel()
        if Task.isCancelled { throw SuggesterError.cancelled }
        if box.timedOut { throw SuggesterError.timedOut }
        func tail(_ url: URL) -> String {
            ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
                .split(separator: "\n").suffix(3).joined(separator: " | ")
        }
        guard status == 0 else {
            let msg = tail(errURL).isEmpty ? tail(outURL) : tail(errURL)
            throw SuggesterError.failed(status, msg)
        }
        return (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
    }
}

/// Process isn't Sendable; the timer and cancel handler only call `stop`.
/// A stop that arrives before launch is remembered and applied right after
/// it (`terminate()` on a process that hasn't launched raises). `timedOut`
/// is set only when a timeout stop actually terminates a running process,
/// so a timer firing after a normal exit doesn't turn it into a timeout.
package final class ProcessBox: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var launched = false
    private var stopRequest: Bool?              // nil: none; else whether it was a timeout
    private var _timedOut = false
    package init(_ p: Process) { process = p }

    package var timedOut: Bool { lock.withLock { _timedOut } }

    package func launch() throws {
        try lock.withLock {
            try process.run()
            launched = true
            if let timedOut = stopRequest { terminate(timedOut: timedOut) }
        }
    }

    package func stop(timedOut: Bool) {
        lock.withLock {
            guard stopRequest == nil else { return }
            stopRequest = timedOut
            if launched { terminate(timedOut: timedOut) }
        }
    }

    /// Caller holds the lock.
    private func terminate(timedOut: Bool) {
        guard process.isRunning else { return }
        process.terminate()
        if timedOut { _timedOut = true }
    }
}
