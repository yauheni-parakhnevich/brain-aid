import Foundation

public struct VaultSnippet: Equatable, Sendable {
    public var path: String       // vault-relative
    public var score: Int         // distinct query terms matched
    public var text: String
    public init(path: String, score: Int, text: String) { self.path = path; self.score = score; self.text = text }
}

public enum VaultSearch {
    public static let stopWords: Set<String> = [
        "about", "above", "after", "again", "also", "because", "been", "before", "being", "both",
        "could", "does", "doing", "done", "each", "even", "from", "have", "having", "here", "into",
        "just", "know", "like", "make", "many", "more", "most", "much", "must", "need", "only",
        "other", "over", "really", "right", "same", "should", "some", "such", "sure", "than",
        "that", "their", "them", "then", "there", "these", "they", "thing", "think", "this",
        "those", "through", "very", "want", "were", "what", "when", "where", "which", "while",
        "will", "with", "would", "yeah", "your", "okay", "going", "yes",
    ]

    static func tokens(_ s: String) -> [String] {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Up to `limit` search terms from the most recent lines: words of 4+
    /// letters, not stop words, not numbers. Rarest in `window` first, then
    /// most recently said.
    public static func queryTerms(recent: [String], window: String, limit: Int = 8) -> [String] {
        let candidates = recent.flatMap(tokens)
        var lastIndex: [String: Int] = [:]
        for (i, w) in candidates.enumerated()
        where w.count >= 4 && !stopWords.contains(w) && Int(w) == nil {
            lastIndex[w] = i
        }
        var counts: [String: Int] = [:]
        for w in tokens(window) { counts[w, default: 0] += 1 }
        return lastIndex.keys
            .sorted { a, b in
                let ca = counts[a] ?? 0, cb = counts[b] ?? 0
                return ca != cb ? ca < cb : lastIndex[a]! > lastIndex[b]!
            }
            .prefix(limit)
            .map { $0 }
    }

    /// rg searches `.` and runs with the vault as its working directory:
    /// rg matches globs against the path as given, so an exclude glob like
    /// `!Projects/Acme/**` only works on vault-relative paths.
    public static func rgArguments(terms: [String], excludeFolder: String?) -> [String] {
        var args = ["--json", "-i", "-F", "--max-count", "20", "--max-columns", "300",
                    "--glob", "*.md", "--glob", "!.obsidian/**"]
        if let ex = excludeFolder?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !ex.isEmpty {
            args += ["--glob", "!\(escapeGlob(ex))/**"]
        }
        for t in terms { args += ["-e", t] }
        return args + ["."]
    }

    /// Folder names may contain glob metacharacters, e.g. "[Archive]".
    static func escapeGlob(_ s: String) -> String {
        var out = ""
        for ch in s {
            if "*?[]{}\\".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    struct Match { var path: String; var line: Int; var terms: Set<String> }

    /// Parses rg `--json` output; tolerates a truncated final line (timeout).
    static func parseMatches(_ out: Data) -> [Match] {
        String(decoding: out, as: UTF8.self).split(separator: "\n").compactMap { line in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["type"] as? String == "match",
                  let data = obj["data"] as? [String: Any],
                  let path = (data["path"] as? [String: Any])?["text"] as? String,
                  let lineNo = data["line_number"] as? Int else { return nil }
            let subs = (data["submatches"] as? [[String: Any]] ?? [])
                .compactMap { ($0["match"] as? [String: Any])?["text"] as? String }
                .map { $0.lowercased() }
            return Match(path: path, line: lineNo, terms: Set(subs))
        }
    }

    /// Lines around `line` (1-based), at most 800 characters.
    static func snippet(file: String, line: Int, radius: Int = 3) -> String {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return "" }
        let lines = text.components(separatedBy: "\n")
        let lo = max(0, line - 1 - radius), hi = min(lines.count, line + radius)
        guard lo < hi else { return "" }
        return String(lines[lo..<hi].joined(separator: "\n").prefix(800))
    }

    /// Top `limit` notes by distinct terms matched, each with a snippet around
    /// its first match. rg is killed after `timeout`; whatever it printed by
    /// then is used. Never throws: no rg or no terms → [].
    public static func search(terms: [String], vault: String, excludeFolder: String?,
                              rgBinary: String, timeout: TimeInterval = 1.5, limit: Int = 5) -> [VaultSnippet] {
        guard !terms.isEmpty, FileManager.default.isExecutableFile(atPath: rgBinary) else { return [] }
        let fm = FileManager.default
        let outURL = fm.temporaryDirectory.appendingPathComponent("tp-rg-\(UUID().uuidString).json")
        fm.createFile(atPath: outURL.path, contents: nil)
        defer { try? fm.removeItem(at: outURL) }
        guard let out = try? FileHandle(forWritingTo: outURL) else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: rgBinary)
        p.arguments = rgArguments(terms: terms, excludeFolder: excludeFolder)
        p.currentDirectoryURL = URL(fileURLWithPath: vault)
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { try? out.close(); return [] }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
        try? out.close()

        let vaultURL = URL(fileURLWithPath: vault)
        let root = vaultURL.resolvingSymlinksInPath().standardizedFileURL.path
        func abs(_ path: String) -> String {
            path.hasPrefix("/") ? path : vaultURL.appendingPathComponent(path).standardizedFileURL.path
        }
        func rel(_ path: String) -> String {
            let a = URL(fileURLWithPath: abs(path)).resolvingSymlinksInPath().standardizedFileURL.path
            return a.hasPrefix(root + "/") ? String(a.dropFirst(root.count + 1)) : path
        }
        var byFile: [String: (terms: Set<String>, first: Int, abs: String)] = [:]
        for m in parseMatches((try? Data(contentsOf: outURL)) ?? Data()) {
            let key = rel(m.path)
            var e = byFile[key] ?? ([], m.line, abs(m.path))
            e.terms.formUnion(m.terms)
            e.first = min(e.first, m.line)
            byFile[key] = e
        }
        return byFile
            .sorted { $0.value.terms.count != $1.value.terms.count ? $0.value.terms.count > $1.value.terms.count : $0.key < $1.key }
            .prefix(limit)
            .map { key, e in VaultSnippet(path: key, score: e.terms.count, text: snippet(file: e.abs, line: e.first)) }
    }
}
