import Foundation

/// A context the user picked before: a vault-relative folder and its prompt.
public struct RecentContext: Codable, Equatable, Sendable {
    public var folder: String
    public var prompt: String
    public init(folder: String, prompt: String) { self.folder = folder; self.prompt = prompt }
}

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
    /// Obsidian vault root. nil → the app asks on first use.
    public var vaultPath: String? = nil
    public var claudeBinary = "~/.local/bin/claude"
    /// Absolute: an app launched from Finder has no Homebrew PATH.
    public var rgBinary = "/opt/homebrew/bin/rg"
    public var suggestionModel = "sonnet"
    public var contextCapBytes = 60_000
    public var transcriptWindowSeconds = 300
    public var hotkey = "ctrl+opt+space"
    public var recentContexts: [RecentContext] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TeleprompterConfig()
        wlkBinary = try c.decodeIfPresent(String.self, forKey: .wlkBinary) ?? d.wlkBinary
        wlkModel = try c.decodeIfPresent(String.self, forKey: .wlkModel) ?? d.wlkModel
        wlkBackend = try c.decodeIfPresent(String.self, forKey: .wlkBackend) ?? d.wlkBackend
        wlkPort = try c.decodeIfPresent(Int.self, forKey: .wlkPort) ?? d.wlkPort
        recorderSupportDir = try c.decodeIfPresent(String.self, forKey: .recorderSupportDir) ?? d.recorderSupportDir
        vaultPath = try c.decodeIfPresent(String.self, forKey: .vaultPath) ?? d.vaultPath
        claudeBinary = try c.decodeIfPresent(String.self, forKey: .claudeBinary) ?? d.claudeBinary
        rgBinary = try c.decodeIfPresent(String.self, forKey: .rgBinary) ?? d.rgBinary
        suggestionModel = try c.decodeIfPresent(String.self, forKey: .suggestionModel) ?? d.suggestionModel
        contextCapBytes = try c.decodeIfPresent(Int.self, forKey: .contextCapBytes) ?? d.contextCapBytes
        transcriptWindowSeconds = try c.decodeIfPresent(Int.self, forKey: .transcriptWindowSeconds) ?? d.transcriptWindowSeconds
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? d.hotkey
        recentContexts = try c.decodeIfPresent([RecentContext].self, forKey: .recentContexts) ?? d.recentContexts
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

    /// Most recent first; one entry per folder; at most five.
    public mutating func remember(_ ctx: RecentContext) {
        recentContexts.removeAll { $0.folder == ctx.folder }
        recentContexts.insert(ctx, at: 0)
        if recentContexts.count > 5 { recentContexts.removeLast(recentContexts.count - 5) }
    }

    /// Writes config.json (pretty, sorted). Errors are returned, not thrown,
    /// so the UI can show them.
    @discardableResult
    public func save() -> Error? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try encoder.encode(self).write(to: Self.supportDir.appendingPathComponent("config.json"), options: .atomic)
            return nil
        } catch { return error }
    }
}
