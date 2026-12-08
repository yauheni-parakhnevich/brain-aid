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

    /// As `queryTerms(recent:window:limit:)`, but a detected question's own
    /// terms come first: the lines around it (often the user's previous
    /// answer) only fill the remaining slots.
    public static func queryTerms(question: String?, recent: [String], window: String, limit: Int = 8) -> [String] {
        let first = question.map { queryTerms(recent: [$0], window: window, limit: limit) } ?? []
        let rest = queryTerms(recent: recent, window: window, limit: limit).filter { !first.contains($0) }
        return Array((first + rest).prefix(limit))
    }

    /// rg searches `.` and runs with the vault as its working directory:
    /// rg matches globs against the path as given, so an exclude glob like
    /// `!Projects/Acme/**` only works on vault-relative paths.
    /// Output is one line per match, `<path>\0<line>:<matched text>`: much
    /// smaller and cheaper to parse than `--json`, which repeats whole lines.
    /// `--max-count` is per file and counts lines, so it is generous: a rare
    /// term below many lines of a common one must still be seen.
    /// What vault search looks at: Markdown, not Obsidian's own settings.
    public static let vaultGlobs = ["*.md", "!.obsidian/**"]

    /// `noIgnore`: also search files that .gitignore and friends exclude.
    public static func rgArguments(terms: [String], excludeFolder: String?, globs: [String] = vaultGlobs,
                                   noIgnore: Bool = false) -> [String] {
        var args = ["--only-matching", "--null", "--line-number", "--with-filename", "--no-heading",
                    "--color", "never", "-i", "-F", "--max-count", "200", "--max-columns", "300",
                    "--glob-case-insensitive"]   // "*.md" also matches "Note.MD", as loading does
        if noIgnore { args.append("--no-ignore") }
        for g in globs { args += ["--glob", g] }
        if let ex = excludeFolder?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !ex.isEmpty {
            args += ["--glob", "!\(escapeGlob(ex))/**"]
        }
        for t in terms { args += ["-e", t] }
        return args + ["."]
    }

    /// Folder names may contain glob metacharacters, e.g. "[Archive]".
    public static func escapeGlob(_ s: String) -> String {
        var out = ""
        for ch in s {
            if "*?[]{}\\".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    struct Match { var path: String; var line: Int; var terms: Set<String> }

    /// Context lines either side of the matched line in a snippet.
    static let snippetRadius = 3

    /// The matched line whose snippet window (±`radius` lines) holds the
    /// most distinct terms, earliest on ties: a note's first match is often a
    /// title or header, not the passage that answers. Returns the line and
    /// its own terms (to centre an over-long line on).
    static func bestLine(_ lines: [Int: Set<String>], radius: Int) -> (Int, Set<String>) {
        let sorted = lines.keys.sorted()
        var best = (line: sorted.first ?? 1, score: -1)
        for l in sorted {
            var window = Set<String>()
            for m in sorted where abs(m - l) <= radius { window.formUnion(lines[m]!) }
            if window.count > best.score { best = (l, window.count) }
        }
        return (best.line, lines[best.line] ?? [])
    }

    /// Parses rg's `<path>\0<line>:<match>` lines. An unterminated last line
    /// (rg stopped at the timeout) is dropped: its match may be cut short.
    static func parseMatches(_ out: Data) -> [Match] {
        var bytes = out[...]
        if let lastNewline = bytes.lastIndex(of: UInt8(ascii: "\n")) {
            bytes = bytes[..<lastNewline]
        } else {
            return []
        }
        var matches: [Match] = []
        // Filenames containing newlines are not supported: they split the record.
        for line in bytes.split(separator: UInt8(ascii: "\n")) {
            guard let nul = line.firstIndex(of: 0),
                  let colon = line[nul...].firstIndex(of: UInt8(ascii: ":")),
                  let lineNo = Int(String(decoding: line[line.index(after: nul)..<colon], as: UTF8.self))
            else { continue }
            let text = String(decoding: line[line.index(after: colon)...], as: UTF8.self).lowercased()
            matches.append(Match(path: String(decoding: line[..<nul], as: UTF8.self), line: lineNo, terms: [text]))
        }
        return matches
    }

    /// The matched line (1-based `line`) plus context lines either side while
    /// `budget` characters last. The matched line alone is capped at
    /// `lineCap`, as a window around its first term. Non-UTF-8 text is decoded
    /// lossily; `\r` is dropped.
    static func snippet(file: String, line: Int, terms: Set<String> = [], radius: Int = 3,
                        lineCap: Int = 300, budget: Int = 800) -> String {
        guard let data = FileManager.default.contents(atPath: file) else { return "" }
        let lines = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\r", with: "")
            .components(separatedBy: "\n")
        let i = line - 1
        guard lines.indices.contains(i) else { return "" }
        let match = window(lines[i], around: terms, cap: lineCap)
        var parts = [match]
        var used = match.count
        var lo = i, hi = i
        while lo > max(0, i - radius) || hi < min(lines.count - 1, i + radius) {
            var grew = false
            if lo > max(0, i - radius), used + 1 + lines[lo - 1].count <= budget {
                lo -= 1; parts.insert(lines[lo], at: 0); used += 1 + lines[lo].count; grew = true
            }
            if hi < min(lines.count - 1, i + radius), used + 1 + lines[hi + 1].count <= budget {
                hi += 1; parts.append(lines[hi]); used += 1 + lines[hi].count; grew = true
            }
            if !grew { break }
        }
        return parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `text` if it fits in `cap`; else `cap` characters starting a little
    /// before the first of `terms` (or the head if none occurs).
    static func window(_ text: String, around terms: Set<String>, cap: Int) -> String {
        guard text.count > cap else { return text }
        let lower = text.lowercased()
        let hit = terms.compactMap { lower.range(of: $0)?.lowerBound }.min()
        // lowercased() can change lengths for a few scripts; fall back to the head.
        guard let hit, lower.count == text.count else { return String(text.prefix(cap)) }
        let offset = max(0, min(lower.distance(from: lower.startIndex, to: hit) - cap / 4, text.count - cap))
        let from = text.index(text.startIndex, offsetBy: offset)
        return String(text[from...].prefix(cap))
    }

    /// Top `limit` notes by distinct terms matched (then by matches), each with a snippet around
    /// its first match. rg is stopped after `timeout` (SIGTERM, then SIGKILL);
    /// whatever it printed by then is used. Never throws: no rg or no terms → [].
    public static func search(terms: [String], vault: String, excludeFolder: String?,
                              rgBinary: String, globs: [String] = vaultGlobs, noIgnore: Bool = false,
                              timeout: TimeInterval = 1.5, limit: Int = 5) -> [VaultSnippet] {
        guard !terms.isEmpty, FileManager.default.isExecutableFile(atPath: rgBinary) else { return [] }
        let fm = FileManager.default
        let outURL = fm.temporaryDirectory.appendingPathComponent("tp-rg-\(UUID().uuidString).out")
        fm.createFile(atPath: outURL.path, contents: nil)
        defer { try? fm.removeItem(at: outURL) }
        guard let out = try? FileHandle(forWritingTo: outURL) else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: rgBinary)
        p.arguments = rgArguments(terms: terms, excludeFolder: excludeFolder, globs: globs, noIgnore: noIgnore)
        p.currentDirectoryURL = URL(fileURLWithPath: vault)
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { try? out.close(); return [] }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            if exited.wait(timeout: .now() + 0.2) == .timedOut {
                kill(p.processIdentifier, SIGKILL)
                // Bounded: an unkillable rg (e.g. stuck in the kernel) must not
                // hang the caller; use what it printed so far.
                _ = exited.wait(timeout: .now() + 1)
            }
        }
        try? out.close()

        // rg prints paths relative to `.`, as "./dir/note.md".
        let root = URL(fileURLWithPath: vault).standardizedFileURL.path
        var relCache: [String: String] = [:]
        func rel(_ raw: String) -> String {
            if let r = relCache[raw] { return r }
            var r = raw
            if r.hasPrefix("./") { r.removeFirst(2) }
            else if r.hasPrefix(root + "/") { r.removeFirst(root.count + 1) }
            relCache[raw] = r
            return r
        }
        var byFile: [String: (terms: Set<String>, hits: Int, lines: [Int: Set<String>])] = [:]
        for m in parseMatches((try? Data(contentsOf: outURL)) ?? Data()) {
            let key = rel(m.path)
            var e = byFile[key] ?? ([], 0, [:])
            e.terms.formUnion(m.terms)
            e.hits += 1
            e.lines[m.line, default: []].formUnion(m.terms)
            byFile[key] = e
        }
        var hits: [VaultSnippet] = []
        // Distinct terms first; then more matches, so near-identical notes
        // that tie on terms don't win by path order alone.
        for (key, e) in byFile.sorted(by: { a, b in
            if a.value.terms.count != b.value.terms.count { return a.value.terms.count > b.value.terms.count }
            if a.value.hits != b.value.hits { return a.value.hits > b.value.hits }
            return a.key < b.key
        }) {
            let (line, terms) = bestLine(e.lines, radius: snippetRadius)
            let text = snippet(file: root + "/" + key, line: line, terms: terms, radius: snippetRadius)
            if text.isEmpty { continue }
            hits.append(VaultSnippet(path: key, score: e.terms.count, text: text))
            if hits.count == limit { break }
        }
        return hits
    }
}
