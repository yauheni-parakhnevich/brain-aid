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
        _ = UnixSocket.writeAll(fd, Data("\"\(cmd.rawValue)\"\n".utf8))
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &buf, buf.count)
        guard n > 0 else {
            return .failure(NSError(domain: "teleprompter", code: 2,
                                    userInfo: [NSLocalizedDescriptionKey: "no reply from hearingaid"]))
        }
        var data = Data(buf[0..<n])
        if data.last == UInt8(ascii: "\n") { data.removeLast() }
        return Result { try JSONDecoder().decode(RecorderReply.self, from: data) }
    }
}
