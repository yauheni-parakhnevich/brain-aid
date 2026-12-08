import Foundation

/// hearingaid's control reply (`ControlProtocol.swift` there).
public struct RecorderReply: Codable, Equatable, Sendable {
    public var ok: Bool
    public var state: String
    public var message: String
    public var folder: String?
}

public enum RecorderControl {
    public enum Command: String, Sendable { case start, startMicOnly, stop, status }

    /// Sends one command and waits for the reply. `stop` blocks until
    /// hearingaid has finished transcribing — minutes — so never call this on
    /// the main actor.
    public static func send(_ cmd: Command, socketPath: String) -> Result<RecorderReply, Error> {
        guard let fd = UnixSocket.connect(path: socketPath) else {
            return .failure(NSError(domain: "teleprompter", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey: "hearingaid is not running"]))
        }
        defer { close(fd) }
        if cmd != .stop {
            // ControlServer is serial: during post-processing it won't answer.
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        }
        guard UnixSocket.writeAll(fd, Data("\"\(cmd.rawValue)\"\n".utf8)) else {
            return .failure(NSError(domain: "teleprompter", code: 3,
                                    userInfo: [NSLocalizedDescriptionKey: "could not send command to hearingaid"]))
        }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while !data.contains(UInt8(ascii: "\n")) {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
        }
        guard !data.isEmpty else {
            return .failure(NSError(domain: "teleprompter", code: 2,
                                    userInfo: [NSLocalizedDescriptionKey: "no reply from hearingaid"]))
        }
        if let nl = data.firstIndex(of: UInt8(ascii: "\n")) { data = data[data.startIndex..<nl] }
        return Result { try JSONDecoder().decode(RecorderReply.self, from: data) }
    }
}
