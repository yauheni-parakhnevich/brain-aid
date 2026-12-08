import Foundation

public struct ObsidianVault: Equatable, Sendable {
    public var name: String
    public var path: String
    public init(name: String, path: String) { self.name = name; self.path = path }
}

public enum ObsidianVaults {
    public static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/obsidian/obsidian.json")
    }

    /// Vaults known to Obsidian: those open in Obsidian (`"open": true`)
    /// first, then each group most recently used first. So `first` is the
    /// vault the user is working in, falling back to the most recent one.
    public static func parse(_ data: Data) -> [ObsidianVault] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vaults = obj["vaults"] as? [String: [String: Any]] else { return [] }
        return vaults.values
            .compactMap { v -> (vault: ObsidianVault, open: Bool, ts: Double)? in
                guard let path = v["path"] as? String else { return nil }
                let ts = (v["ts"] as? NSNumber)?.doubleValue ?? 0
                let open = (v["open"] as? Bool) ?? false
                return (ObsidianVault(name: (path as NSString).lastPathComponent, path: path), open, ts)
            }
            .sorted { $0.open != $1.open ? $0.open : $0.ts > $1.ts }
            .map(\.vault)
    }

    public static func load() -> [ObsidianVault] {
        (try? Data(contentsOf: configURL)).map(parse) ?? []
    }

    /// Query values keep only unreserved ASCII and "/"; everything else,
    /// including "&", "+", "=", "'" and non-ASCII, is percent-encoded.
    static let queryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")

    /// `obsidian://open?vault=<name>&file=<path without .md>`. Obsidian
    /// identifies a vault by its folder name.
    public static func openURL(vaultPath: String, notePath: String) -> URL? {
        var file = notePath
        if file.hasSuffix(".md") { file.removeLast(3) }
        func enc(_ s: String) -> String? { s.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) }
        guard let vault = enc((vaultPath as NSString).lastPathComponent), let file = enc(file) else { return nil }
        var c = URLComponents()
        c.scheme = "obsidian"
        c.host = "open"
        c.percentEncodedQueryItems = [URLQueryItem(name: "vault", value: vault),
                                      URLQueryItem(name: "file", value: file)]
        return c.url
    }
}
