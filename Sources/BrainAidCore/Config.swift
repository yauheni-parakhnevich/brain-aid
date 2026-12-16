import Foundation

/// A context the user picked before: a folder, its prompt, and which
/// sources suggestions draw on.
public struct RecentContext: Codable, Equatable, Sendable {
    /// Vault-relative ("" for the vault root) when inside the vault, else an
    /// absolute path. See `ContextStore.folderURL` / `storedFolder`.
    public var folder: String
    public var prompt: String
    /// Send or search the context folder.
    public var useFolder: Bool
    /// Search the vault for related notes.
    public var useVault: Bool
    public init(folder: String, prompt: String, useFolder: Bool = true, useVault: Bool = true) {
        self.folder = folder; self.prompt = prompt; self.useFolder = useFolder; self.useVault = useVault
    }

    private enum CodingKeys: String, CodingKey { case folder, prompt, useFolder, useVault }

    /// Entries written before the source switches existed use both.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        folder = try c.decode(String.self, forKey: .folder)
        prompt = try c.decode(String.self, forKey: .prompt)
        useFolder = try c.decodeIfPresent(Bool.self, forKey: .useFolder) ?? true
        useVault = try c.decodeIfPresent(Bool.self, forKey: .useVault) ?? true
    }
}

/// `~/Library/Application Support/brain-aid/config.json`. Every key is
/// optional in the file; missing ones take the defaults below.
public struct BrainAidConfig: Codable, Equatable, Sendable {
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

    enum CodingKeys: String, CodingKey, CaseIterable {
        case wlkBinary, wlkModel, wlkBackend, wlkPort, recorderSupportDir, vaultPath, claudeBinary,
             rgBinary, suggestionModel, contextCapBytes, transcriptWindowSeconds, hotkey, recentContexts
    }

    /// Each key falls back to its default on its own: a missing or wrongly
    /// typed key does not reset the others. Throws only when the data is not
    /// a JSON object.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BrainAidConfig()
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        wlkBinary = get(.wlkBinary, d.wlkBinary)
        wlkModel = get(.wlkModel, d.wlkModel)
        wlkBackend = get(.wlkBackend, d.wlkBackend)
        wlkPort = get(.wlkPort, d.wlkPort)
        recorderSupportDir = get(.recorderSupportDir, d.recorderSupportDir)
        vaultPath = (try? c.decodeIfPresent(String.self, forKey: .vaultPath)) ?? d.vaultPath
        claudeBinary = get(.claudeBinary, d.claudeBinary)
        rgBinary = get(.rgBinary, d.rgBinary)
        suggestionModel = get(.suggestionModel, d.suggestionModel)
        contextCapBytes = get(.contextCapBytes, d.contextCapBytes)
        transcriptWindowSeconds = get(.transcriptWindowSeconds, d.transcriptWindowSeconds)
        hotkey = get(.hotkey, d.hotkey)
        // Element-wise: one bad entry is dropped, not the whole list.
        recentContexts = get(.recentContexts, [Lossy<RecentContext>]()).compactMap(\.value)
    }

    /// Decodes to nil instead of failing.
    private struct Lossy<T: Decodable>: Decodable {
        var value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    public static func expand(_ path: String) -> String {
        if path == "~" { return FileManager.default.homeDirectoryForCurrentUser.path }
        guard path.hasPrefix("~/") else { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path + String(path.dropFirst(1))
    }

    public var audioSocketPath: String { Self.expand(recorderSupportDir) + "/audio.sock" }
    public var controlSocketPath: String { Self.expand(recorderSupportDir) + "/hearingaidd.sock" }

    public static var supportDir: URL {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let url = base.appendingPathComponent("brain-aid", isDirectory: true)
        moveLegacy(from: base.appendingPathComponent("teleprompter", isDirectory: true), to: url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The app was called Teleprompter: its support folder (config.json,
    /// wlk.pid) moves to the new name once, unless that already exists.
    @discardableResult
    public static func moveLegacy(from old: URL, to new: URL) -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path) else { return false }
        return (try? fm.moveItem(at: old, to: new)) != nil
    }

    public static var fileURL: URL { supportDir.appendingPathComponent("config.json") }

    /// The config file could not be read or is not a JSON object.
    public struct FileError: LocalizedError {
        public var path: String
        public var reason: String
        public var errorDescription: String? { "\(path): \(reason)" }
    }

    /// The config, and an error when the file exists but cannot be used. A
    /// missing file is not an error, nor is an empty or whitespace-only one.
    /// On error the defaults are returned, and
    /// `save(to:)` will refuse to replace the file: show the error instead.
    public static func loadReporting(from url: URL = fileURL) -> (BrainAidConfig, Error?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (.init(), nil) }
        do {
            let data = try Data(contentsOf: url)
            if isBlank(data) { return (.init(), nil) }
            return (try JSONDecoder().decode(BrainAidConfig.self, from: data), nil)
        } catch {
            return (.init(), FileError(path: url.path, reason: String(describing: error)))
        }
    }

    /// Empty or only JSON whitespace: treated like a missing file.
    static func isBlank(_ data: Data) -> Bool {
        data.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }
    }

    /// The config file, or the defaults when it is missing or unusable.
    public static func load() -> BrainAidConfig { loadReporting().0 }

    /// Drops `folder` from the recent contexts.
    public mutating func forget(folder: String) {
        recentContexts.removeAll { $0.folder == folder }
    }

    /// Most recent first; one entry per folder; at most five.
    public mutating func remember(_ ctx: RecentContext) {
        recentContexts.removeAll { $0.folder == ctx.folder }
        recentContexts.insert(ctx, at: 0)
        if recentContexts.count > 5 { recentContexts.removeLast(recentContexts.count - 5) }
    }

    /// Writes config.json (pretty, sorted). Keys this version does not know
    /// are kept from the existing file. A blank file is replaced. An existing
    /// file that is not a JSON object is left alone and an error returned.
    /// Errors are returned, not thrown, so the UI can show them.
    @discardableResult
    public func save(to url: URL = fileURL) -> Error? {
        do {
            var merged: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: url.path) {
                let existing = try? Data(contentsOf: url)
                if let existing, Self.isBlank(existing) {
                    // Nothing to keep.
                } else if let existing,
                          let old = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] {
                    merged = old
                    for key in CodingKeys.allCases { merged.removeValue(forKey: key.stringValue) }
                } else {
                    return FileError(path: url.path, reason: "not a JSON object; not overwritten")
                }
            }
            let mine = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] ?? [:]
            merged.merge(mine) { _, new in new }
            let data = try JSONSerialization.data(withJSONObject: merged,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: url, options: .atomic)
            return nil
        } catch { return error }
    }
}
