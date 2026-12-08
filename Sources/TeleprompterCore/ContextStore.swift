import Foundation

public struct ContextNote: Equatable, Sendable {
    /// Shown to the model and used as the link key. Inside the vault:
    /// vault-relative, e.g. "Projects/Acme/a.md". Outside: "<folder name>/<path
    /// in folder>", e.g. "Client X/notes.txt".
    public var path: String
    public var text: String
    /// The note's file on disk (absolute).
    public var fileURL: URL
    /// `fileURL` nil: a note with no file (tests, synthetic notes) gets "/<path>".
    public init(path: String, text: String, fileURL: URL? = nil) {
        self.path = path; self.text = text
        self.fileURL = fileURL ?? URL(fileURLWithPath: "/").appendingPathComponent(path)
    }
}

/// A note file in the context folder, read or not.
public struct ContextFile: Equatable, Sendable {
    /// The note's key, as in `ContextNote.path`.
    public var path: String
    /// Relative to the context folder.
    public var relative: String
    public var fileURL: URL
    public var bytes: Int
    public init(path: String, relative: String, fileURL: URL, bytes: Int) {
        self.path = path; self.relative = relative; self.fileURL = fileURL; self.bytes = bytes
    }
}

public struct ContextBundle: Equatable, Sendable {
    /// As stored in `RecentContext.folder`: vault-relative ("" for the vault
    /// root) when inside the vault, else an absolute path.
    public var folder: String
    /// The notes sent whole with every request; empty when `searched`.
    public var notes: [ContextNote]
    /// Every note file in the folder, sorted by path.
    public var files: [ContextFile]
    /// The folder is larger than the cap: instead of sending it whole, it is
    /// searched for each request like the vault.
    public var searched: Bool
    public var promptFromFolder: String?
    /// The folder is the vault or under it: notes open in Obsidian.
    public var insideVault: Bool
    /// The vault root when inside the vault, else the folder itself.
    public var rootURL: URL
    /// The context folder itself, symlinks resolved.
    public var folderURL: URL
    /// Most note text sent per request (`contextCapBytes`); in search mode,
    /// the budget for best-matching notes sent whole.
    public var capBytes: Int
    /// `files` nil: one per note (tests, synthetic bundles).
    public init(folder: String, notes: [ContextNote], files: [ContextFile]? = nil, searched: Bool = false,
                promptFromFolder: String?, insideVault: Bool = true, rootURL: URL = URL(fileURLWithPath: "/"),
                folderURL: URL? = nil, capBytes: Int = 60_000) {
        self.capBytes = capBytes
        self.folder = folder; self.notes = notes; self.searched = searched; self.promptFromFolder = promptFromFolder
        self.insideVault = insideVault; self.rootURL = rootURL
        self.folderURL = folderURL ?? rootURL
        self.files = files ?? notes.map {
            ContextFile(path: $0.path, relative: $0.path, fileURL: $0.fileURL, bytes: $0.text.utf8.count)
        }
    }
    public static let empty = ContextBundle(folder: "", notes: [], promptFromFolder: nil)
    /// Bytes sent whole with every request.
    public var bytes: Int { notes.reduce(0) { $0 + $1.text.utf8.count } }
    public var totalBytes: Int { files.reduce(0) { $0 + $1.bytes } }
    /// The folder to leave out of vault search: the context folder when it is
    /// a vault subfolder; nil for the vault root or a folder outside the vault.
    public var vaultSearchExclude: String? { insideVault && !folder.isEmpty ? folder : nil }

    /// rg globs matching what `ContextStore.load` reads from this folder.
    public var searchGlobs: [String] {
        if insideVault { return ["*.md"] }
        return ContextStore.outsideExtensions.sorted().map { "*.\($0)" }
            + ContextStore.skippedDirectories.sorted().map { "!**/\(VaultSearch.escapeGlob($0))/**" }
    }

    /// In search mode, the folder's best `limit` matches for `terms`, keyed
    /// like its notes; [] when the folder is sent whole. Matches are sent
    /// whole, best first, while they fit in `capBytes`; the rest as excerpts.
    public func search(terms: [String], rgBinary: String, limit: Int = 10) -> [VaultSnippet] {
        guard searched else { return [] }
        let byRelative = Dictionary(files.map { ($0.relative, $0) }, uniquingKeysWith: { a, _ in a })
        // Over-fetch: hits that are not context notes (e.g. `_prompt.md`) are dropped.
        let hits = VaultSearch.search(terms: terms, vault: folderURL.path, excludeFolder: nil, rgBinary: rgBinary,
                                      globs: searchGlobs, noIgnore: true, limit: limit * 2)
        var used = 0
        return hits.compactMap { h -> VaultSnippet? in
            guard let f = byRelative[h.path] else { return nil }
            return VaultSnippet(path: f.path, score: h.score, text: h.text)
        }.prefix(limit).map { h in
            guard let f = files.first(where: { $0.path == h.path }), used + f.bytes <= capBytes,
                  let text = try? String(contentsOf: f.fileURL, encoding: .utf8) else { return h }
            used += text.utf8.count
            return VaultSnippet(path: h.path, score: h.score, text: text)
        }
    }
}

public enum ContextStore {
    public static let promptFile = "_prompt.md"
    /// Note types read from a folder outside the vault.
    public static let outsideExtensions: Set<String> = ["md", "markdown", "txt"]
    /// Directories skipped outside the vault (hidden ones are always skipped).
    public static let skippedDirectories: Set<String> = [
        "node_modules", ".build", "build", "dist", "vendor", "Pods", "DerivedData",
    ]

    static func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    /// `url` relative to `root` ("" for root itself), or nil when not under it.
    static func relative(_ url: URL, to root: URL) -> String? {
        let p = canonical(url), r = canonical(root)
        if p == r { return "" }
        let prefix = r.hasSuffix("/") ? r : r + "/"
        return p.hasPrefix(prefix) ? String(p.dropFirst(prefix.count)) : nil
    }

    /// The folder for a `RecentContext.folder` string: absolute when it starts
    /// with "/", "~/" or is "~", else relative to the vault (nil without a vault).
    public static func folderURL(_ stored: String, vaultPath: String?) -> URL? {
        if stored == "~" || stored.hasPrefix("/") || stored.hasPrefix("~/") {
            return URL(fileURLWithPath: TeleprompterConfig.expand(stored), isDirectory: true)
        }
        guard let vaultPath else { return nil }
        let root = URL(fileURLWithPath: TeleprompterConfig.expand(vaultPath), isDirectory: true)
        return stored.isEmpty ? root : root.appendingPathComponent(stored, isDirectory: true)
    }

    /// The inverse of `folderURL`: vault-relative inside the vault ("" for its
    /// root), else the absolute path.
    public static func storedFolder(_ folder: URL, vaultPath: String?) -> String {
        if let vaultPath,
           let rel = relative(folder, to: URL(fileURLWithPath: TeleprompterConfig.expand(vaultPath))) {
            return rel
        }
        return folder.standardizedFileURL.path
    }

    /// The context folder's notes. Inside the vault: every `.md`, keyed by
    /// vault-relative path. Outside (or with no vault): `.md`, `.markdown` and
    /// `.txt`, keyed by "<folder name>/<path>", skipping build and dependency
    /// directories. Hidden files are always skipped. `_prompt.md` at the
    /// folder's root is returned separately. When the files add up to more
    /// than `capBytes`, none is read: the bundle is `searched` instead.
    public static func load(folder: URL, vaultRoot: URL?, capBytes: Int) throws -> ContextBundle {
        let fm = FileManager.default
        // The enumerator does not follow a symlink at the folder itself.
        let resolved = folder.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue,
              let e = fm.enumerator(at: resolved, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                    options: [.skipsHiddenFiles]) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let folderInVault = vaultRoot.flatMap { relative(folder, to: $0) }
        let inside = folderInVault != nil
        let name = folder.standardizedFileURL.lastPathComponent
        // Keys come from the enumerated (unresolved) path, so a symlinked file
        // is keyed by where it sits, not by its target.
        let rootPath = resolved.standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        func inFolder(_ url: URL) -> String? {
            let p = url.standardizedFileURL.path
            return p.hasPrefix(rootPrefix) ? String(p.dropFirst(rootPrefix.count)) : nil
        }
        func key(_ rel: String) -> String {
            if let folderInVault { return folderInVault.isEmpty ? rel : folderInVault + "/" + rel }
            return name + "/" + rel
        }
        var files: [ContextFile] = []
        var prompt: String?
        for case let url as URL in e {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values?.isDirectory == true {
                if !inside, skippedDirectories.contains(url.lastPathComponent) { e.skipDescendants() }
                continue
            }
            let ext = url.pathExtension.lowercased()
            guard inside ? ext == "md" : outsideExtensions.contains(ext),
                  let rel = inFolder(url) else { continue }
            if rel == promptFile {
                prompt = (try? String(contentsOf: url, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }
            files.append(ContextFile(path: key(rel), relative: rel, fileURL: url, bytes: values?.fileSize ?? 0))
        }
        files.sort { $0.path < $1.path }

        let searched = files.reduce(0) { $0 + $1.bytes } > capBytes
        var notes: [ContextNote] = []
        if !searched {
            var readable: [ContextFile] = []
            for f in files {
                guard let text = try? String(contentsOf: f.fileURL, encoding: .utf8) else { continue }
                notes.append(ContextNote(path: f.path, text: text, fileURL: f.fileURL))
                readable.append(f)
            }
            files = readable
        }
        return ContextBundle(folder: folderInVault ?? folder.standardizedFileURL.path, notes: notes,
                             files: files, searched: searched, promptFromFolder: prompt,
                             insideVault: inside, rootURL: inside ? vaultRoot! : folder, folderURL: resolved,
                             capBytes: capBytes)
    }
}
