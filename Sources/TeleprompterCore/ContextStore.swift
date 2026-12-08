import Foundation

public struct ContextNote: Equatable, Sendable {
    public var path: String       // vault-relative, e.g. "Projects/Acme/a.md"
    public var text: String
    public init(path: String, text: String) { self.path = path; self.text = text }
}

public struct ContextBundle: Equatable, Sendable {
    public var folder: String     // vault-relative
    public var notes: [ContextNote]
    public var truncated: Bool
    public var promptFromFolder: String?
    public init(folder: String, notes: [ContextNote], truncated: Bool, promptFromFolder: String?) {
        self.folder = folder; self.notes = notes; self.truncated = truncated; self.promptFromFolder = promptFromFolder
    }
    public static let empty = ContextBundle(folder: "", notes: [], truncated: false, promptFromFolder: nil)
    public var bytes: Int { notes.reduce(0) { $0 + $1.text.utf8.count } }
}

public enum ContextStore {
    public static let promptFile = "_prompt.md"

    /// Every `.md` under `folder` (recursive, hidden files skipped), sorted by
    /// path, until `capBytes` of text. `_prompt.md` is returned separately.
    public static func load(folder: URL, vaultRoot: URL, capBytes: Int) throws -> ContextBundle {
        func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
        let root = canonical(vaultRoot)
        func rel(_ url: URL) -> String {
            let p = canonical(url)
            return p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : url.lastPathComponent
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue,
              let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [.skipsHiddenFiles]) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let folderPath = canonical(folder)
        var files: [URL] = []
        var prompt: String?
        for case let url as URL in e where url.pathExtension.lowercased() == "md" {
            if url.lastPathComponent == promptFile, canonical(url.deletingLastPathComponent()) == folderPath {
                prompt = (try? String(contentsOf: url, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continue
            }
            files.append(url)
        }
        files.sort { rel($0) < rel($1) }

        var notes: [ContextNote] = []
        var used = 0
        var truncated = false
        for url in files {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let size = text.utf8.count
            if used + size <= capBytes {
                notes.append(ContextNote(path: rel(url), text: text))
                used += size
                continue
            }
            truncated = true
            if notes.isEmpty {        // the first note alone is too big: keep its head
                notes.append(ContextNote(path: rel(url), text: head(text, maxBytes: capBytes)))
            }
            break
        }
        return ContextBundle(folder: rel(folder), notes: notes, truncated: truncated, promptFromFolder: prompt)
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
