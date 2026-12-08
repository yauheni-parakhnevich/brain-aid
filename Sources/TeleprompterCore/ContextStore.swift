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

public struct ContextBundle: Equatable, Sendable {
    /// As stored in `RecentContext.folder`: vault-relative ("" for the vault
    /// root) when inside the vault, else an absolute path.
    public var folder: String
    public var notes: [ContextNote]
    public var truncated: Bool
    public var promptFromFolder: String?
    /// The folder is the vault or under it: notes open in Obsidian.
    public var insideVault: Bool
    /// The vault root when inside the vault, else the folder itself.
    public var rootURL: URL
    public init(folder: String, notes: [ContextNote], truncated: Bool, promptFromFolder: String?,
                insideVault: Bool = true, rootURL: URL = URL(fileURLWithPath: "/")) {
        self.folder = folder; self.notes = notes; self.truncated = truncated; self.promptFromFolder = promptFromFolder
        self.insideVault = insideVault; self.rootURL = rootURL
    }
    public static let empty = ContextBundle(folder: "", notes: [], truncated: false, promptFromFolder: nil)
    public var bytes: Int { notes.reduce(0) { $0 + $1.text.utf8.count } }
    /// The folder to leave out of vault search: the context folder when it is
    /// a vault subfolder; nil for the vault root or a folder outside the vault.
    public var vaultSearchExclude: String? { insideVault && !folder.isEmpty ? folder : nil }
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

    /// The context folder's notes, sorted by path, until `capBytes` of text.
    /// Inside the vault: every `.md`, keyed by vault-relative path. Outside
    /// (or with no vault): `.md`, `.markdown` and `.txt`, keyed by
    /// "<folder name>/<path>", skipping build and dependency directories.
    /// Hidden files are always skipped. `_prompt.md` at the folder's root is
    /// returned separately.
    public static func load(folder: URL, vaultRoot: URL?, capBytes: Int) throws -> ContextBundle {
        let fm = FileManager.default
        // The enumerator does not follow a symlink at the folder itself.
        let resolved = folder.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue,
              let e = fm.enumerator(at: resolved, includingPropertiesForKeys: [.isDirectoryKey],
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
        var files: [(key: String, url: URL)] = []
        var prompt: String?
        for case let url as URL in e {
            if !inside, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if skippedDirectories.contains(url.lastPathComponent) { e.skipDescendants() }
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
            files.append((key(rel), url))
        }
        files.sort { $0.key < $1.key }

        var notes: [ContextNote] = []
        var used = 0
        var truncated = false
        for (path, url) in files {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let size = text.utf8.count
            if used + size <= capBytes {
                notes.append(ContextNote(path: path, text: text, fileURL: url))
                used += size
                continue
            }
            truncated = true
            if notes.isEmpty {        // the first note alone is too big: keep its head
                notes.append(ContextNote(path: path, text: head(text, maxBytes: capBytes), fileURL: url))
            }
            break
        }
        return ContextBundle(folder: folderInVault ?? folder.standardizedFileURL.path, notes: notes,
                             truncated: truncated, promptFromFolder: prompt,
                             insideVault: inside, rootURL: inside ? vaultRoot! : folder)
    }

    /// The longest prefix of whole characters that fits in `maxBytes` of UTF-8.
    static func head(_ text: String, maxBytes: Int) -> String {
        var out = ""
        var used = 0
        for ch in text {
            let n = ch.utf8.count
            if used + n > maxBytes { break }
            out.append(ch)
            used += n
        }
        return out
    }
}
