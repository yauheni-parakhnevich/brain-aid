import Foundation

/// hearingaid's control reply (`ControlProtocol.swift` there).
public struct RecorderReply: Codable, Equatable, Sendable {
    public var ok: Bool
    public var state: String
    public var message: String
    public var folder: String?

    public init(ok: Bool, state: String, message: String, folder: String? = nil) {
        self.ok = ok; self.state = state; self.message = message; self.folder = folder
    }
}

public enum RecorderControlError: Error, Equatable, LocalizedError {
    /// Nothing accepted the connection: daemon not running (or its backlog is full).
    case notRunning
    case sendFailed
    /// The connection closed without a reply.
    case noReply
    case badReply

    public var errorDescription: String? {
        switch self {
        case .notRunning: "hearingaid is not running"
        case .sendFailed: "could not send command to hearingaid"
        case .noReply: "no reply from hearingaid"
        case .badReply: "unreadable reply from hearingaid"
        }
    }
}

public enum RecorderControl {
    public enum Command: String, Sendable { case start, startMicOnly, stop, status }

    /// Sends one command and waits for the reply, however long it takes.
    ///
    /// hearingaid's control server handles one client at a time and blocks
    /// inside `stop` until its whisper post-processing is done — minutes.
    /// Every command queued behind it waits that long. There is deliberately
    /// no receive timeout: a command that has been written will run anyway,
    /// so giving up would only misreport it (and the daemon's reply write to
    /// a closed socket can raise SIGPIPE there). Never call this on the main
    /// actor or the cooperative pool; use `perform`.
    public static func send(_ cmd: Command, socketPath: String) -> Result<RecorderReply, RecorderControlError> {
        guard let fd = UnixSocket.connect(path: socketPath) else { return .failure(.notRunning) }
        defer { close(fd) }
        guard UnixSocket.writeAll(fd, Data("\"\(cmd.rawValue)\"\n".utf8)) else { return .failure(.sendFailed) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while !data.contains(UInt8(ascii: "\n")) {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
        }
        guard !data.isEmpty else { return .failure(.noReply) }
        if let nl = data.firstIndex(of: UInt8(ascii: "\n")) { data = data[data.startIndex..<nl] }
        guard let reply = try? JSONDecoder().decode(RecorderReply.self, from: data) else { return .failure(.badReply) }
        return .success(reply)
    }

    /// Runs `send` on its own thread (one per call: a hung call must not
    /// hold up the next one) and calls `done` there with the result.
    public static func perform(_ cmd: Command, socketPath: String,
                               done: @escaping @Sendable (Result<RecorderReply, RecorderControlError>) -> Void) {
        let t = Thread { done(send(cmd, socketPath: socketPath)) }
        t.name = "teleprompter.control.\(cmd.rawValue)"
        t.start()
    }
}
