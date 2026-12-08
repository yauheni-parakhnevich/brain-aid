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

    /// Vaults known to Obsidian, most recently used first.
    public static func parse(_ data: Data) -> [ObsidianVault] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vaults = obj["vaults"] as? [String: [String: Any]] else { return [] }
        return vaults.values
            .compactMap { v -> (ObsidianVault, Double)? in
                guard let path = v["path"] as? String else { return nil }
                let ts = (v["ts"] as? NSNumber)?.doubleValue ?? 0
                return (ObsidianVault(name: (path as NSString).lastPathComponent, path: path), ts)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    public static func load() -> [ObsidianVault] {
        (try? Data(contentsOf: configURL)).map(parse) ?? []
    }

    /// `obsidian://open?vault=<name>&file=<path without .md>`. Obsidian
    /// identifies a vault by its folder name.
    public static func openURL(vaultPath: String, notePath: String) -> URL? {
        var file = notePath
        if file.hasSuffix(".md") { file.removeLast(3) }
        var c = URLComponents()
        c.scheme = "obsidian"
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "vault", value: (vaultPath as NSString).lastPathComponent),
                        URLQueryItem(name: "file", value: file)]
        // URLComponents leaves "&" unescaped inside values; escape it explicitly.
        c.percentEncodedQuery = c.percentEncodedQuery?
            .replacingOccurrences(of: "&file=", with: "\u{0}")
            .replacingOccurrences(of: "&", with: "%26")
            .replacingOccurrences(of: "\u{0}", with: "&file=")
        return c.url
    }
}
