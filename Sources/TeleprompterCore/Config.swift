import Foundation

/// `~/Library/Application Support/teleprompter/config.json`. Every key is
/// optional in the file; missing ones take the defaults below.
public struct TeleprompterConfig: Codable, Equatable, Sendable {
    public var wlkBinary = "~/.local/bin/wlk"
    public var wlkModel = "small.en"
    public var wlkBackend = "mlx-whisper"
    public var wlkPort = 8765
    /// hearingaid's support dir: holds `hearingaidd.sock` and `audio.sock`.
    /// Point it elsewhere to develop against `scripts/fake-recorder.py`.
    public var recorderSupportDir = "~/Library/Application Support/hearingaid"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TeleprompterConfig()
        wlkBinary = try c.decodeIfPresent(String.self, forKey: .wlkBinary) ?? d.wlkBinary
        wlkModel = try c.decodeIfPresent(String.self, forKey: .wlkModel) ?? d.wlkModel
        wlkBackend = try c.decodeIfPresent(String.self, forKey: .wlkBackend) ?? d.wlkBackend
        wlkPort = try c.decodeIfPresent(Int.self, forKey: .wlkPort) ?? d.wlkPort
        recorderSupportDir = try c.decodeIfPresent(String.self, forKey: .recorderSupportDir) ?? d.recorderSupportDir
    }

    public static func expand(_ path: String) -> String {
        guard path.hasPrefix("~/") else { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path + String(path.dropFirst(1))
    }

    public var audioSocketPath: String { Self.expand(recorderSupportDir) + "/audio.sock" }
    public var controlSocketPath: String { Self.expand(recorderSupportDir) + "/hearingaidd.sock" }

    public static var supportDir: URL {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/teleprompter", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Loads the config file; a missing or unreadable file gives the defaults.
    public static func load() -> TeleprompterConfig {
        let url = supportDir.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: url),
              let c = try? JSONDecoder().decode(TeleprompterConfig.self, from: data) else { return .init() }
        return c
    }
}
