# Teleprompter Stage 3 — Vault-Grounded Suggestions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** During a call, propose **answers** to questions the other side asks, **questions** for the user to ask, and **facts** from the Obsidian vault. Grounding comes from a chosen context folder plus a prompt, and from keyword search over the vault. Suggestions fire automatically when the other side asks a question, or on a global hotkey.

**Architecture:** Pure, testable pieces in `TeleprompterCore`:
- `ObsidianVaults`: vault list and `obsidian://` links.
- `ContextStore`: the context folder's notes, size-capped.
- `VaultSearch`: query terms, then `rg --json`, then ranked snippets.
- `QuestionTrigger`: an `Others` `?` followed by 2 s of quiet.
- `PromptBuilder`.
- `SuggestionParser`.
- `ClaudeRunner`: `claude -p`, cancellable, with a timeout.
- `Suggester`: an actor that allows one call in flight. Auto triggers collapse into one pending call; a manual trigger pre-empts.
- `SuggestionLog`: appends to `suggestions.md`.
- `Hotkey.parse`.

The app target adds a Carbon global hotkey, a context sheet, three suggestion cards, and the wiring in `AppModel`.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI/AppKit, Carbon `RegisterEventHotKey`, ripgrep (`/opt/homebrew/bin/rg`), `claude -p` (`~/.local/bin/claude`), dependency-free test runner `swift run TeleprompterTests`.

**Spec:** `docs/superpowers/specs/2026-12-08-teleprompter-design.md`. Part 2 covers ContextStore, VaultSearch, Trigger, Suggester and the UI cards; also see "Spike findings".

**Depends on:** stage 2 plan `docs/superpowers/plans/2026-12-08-live-transcript.md` being complete, especially Task 11: `AppModel`, `ContentView` and `TeleprompterApp`. Read those files before Task 10 here, because this plan extends them.

**Execution notes:**
- Plan code has not been compiled. Fix compile errors freely. When a *test* fails, check the expectation's arithmetic before changing the implementation.
- Never run `hearingaid start`/`stop`/`install` while `hearingaid status` says `recording`. Status-only otherwise.
- Never write into `~/Recordings/*` from tests or manual checks. For manual runs with the fake recorder, copy a recording to `/tmp` first (Task 13).
- The vault is `~/Library/CloudStorage/OneDrive-EPAM/Eugene's vault`, about 370 notes, all kept on the device. Tests use a fixture vault in a temp dir, never the real one.

**Known facts (do not re-derive):**
- The `claude -p` flags that strip the user's hooks, plugins and MCP come from hearingaid's `Summarizer`: `-p --model <m> --setting-sources project --strict-mcp-config --tools "" --no-session-persistence --system-prompt <s>`, run with the cwd set to a temp dir.
- A spike call with ~53 KB of input on `sonnet` took **6.5–6.8 s** and returned clean JSON. Items came back as `{"text": …}` objects rather than strings, so the parser accepts both.
- `~/Library/Application Support/obsidian/obsidian.json` has the shape `{"vaults": {"<id>": {"path": "...", "ts": 1783326102306, "open": true}, ...}}`.

---

## File structure

| File | Responsibility |
| --- | --- |
| Modify `Sources/TeleprompterCore/Config.swift` | Stage-3 keys, `RecentContext`, `save()` |
| Create `Sources/TeleprompterCore/ObsidianVaults.swift` | Parse `obsidian.json`; build `obsidian://open` URLs |
| Create `Sources/TeleprompterCore/ContextStore.swift` | Load the context folder's notes (recursive, capped), `_prompt.md` |
| Create `Sources/TeleprompterCore/VaultSearch.swift` | Query terms, rg args, rg JSON parsing, ranking, snippets, timed search |
| Create `Sources/TeleprompterCore/QuestionTrigger.swift` | Detect a question on `Others` deltas and fire after 2 s of quiet |
| Create `Sources/TeleprompterCore/PromptBuilder.swift` | System prompt, input document, allowed note paths |
| Create `Sources/TeleprompterCore/SuggestionParser.swift` | First JSON object, lenient items, validated note links |
| Create `Sources/TeleprompterCore/ClaudeRunner.swift` | `SuggestionRunner` protocol; `claude -p` process, cancel and timeout |
| Create `Sources/TeleprompterCore/Suggester.swift` | Actor: in-flight, pending and pre-emption policy; states |
| Create `Sources/TeleprompterCore/SuggestionLog.swift` | Markdown entries appended to `<recording>/suggestions.md` |
| Create `Sources/TeleprompterCore/Hotkey.swift` | Parse `"ctrl+opt+space"` into a Carbon key code and modifiers |
| Create `Sources/Teleprompter/GlobalHotkey.swift` | Carbon registration |
| Create `Sources/Teleprompter/ContextSheet.swift` | Vault, folder and prompt picker |
| Create `Sources/Teleprompter/SuggestionCards.swift` | Answers / Ask / Facts cards |
| Modify `Sources/Teleprompter/AppModel.swift`, `ContentView.swift` | Wiring and layout |
| Tests `Sources/TeleprompterTests/*Tests.swift` | One file per core unit |

---

### Task 1: Config keys

**Files:**
- Modify: `Sources/TeleprompterCore/Config.swift`
- Test: `Sources/TeleprompterTests/ConfigTests.swift`

- [ ] **Step 1: Failing test.** Append inside `configTests()`'s suite:

```swift
        // Stage 3 keys.
        expectEqual(d.vaultPath, nil)
        expectEqual(d.claudeBinary, "~/.local/bin/claude")
        expectEqual(d.rgBinary, "/opt/homebrew/bin/rg")
        expectEqual(d.suggestionModel, "sonnet")
        expectEqual(d.contextCapBytes, 60_000)
        expectEqual(d.transcriptWindowSeconds, 300)
        expectEqual(d.hotkey, "ctrl+opt+space")
        expectEqual(d.recentContexts, [])

        var r = TeleprompterConfig()
        r.vaultPath = "/v"
        r.remember(RecentContext(folder: "Projects/A", prompt: "p1"))
        r.remember(RecentContext(folder: "Projects/B", prompt: "p2"))
        r.remember(RecentContext(folder: "Projects/A", prompt: "p3"))   // moves to front, replaces prompt
        expectEqual(r.recentContexts.map(\.folder), ["Projects/A", "Projects/B"])
        expectEqual(r.recentContexts.first?.prompt, "p3")
        for i in 0..<10 { r.remember(RecentContext(folder: "F\(i)", prompt: "")) }
        expectEqual(r.recentContexts.count, 5, "keeps five")

        // Round trip through JSON keeps every key.
        let rt = try JSONDecoder().decode(TeleprompterConfig.self, from: JSONEncoder().encode(r))
        expectEqual(rt, r)
```

- [ ] **Step 2: Run** `swift run TeleprompterTests`. Expected: build error, no member `vaultPath`.

- [ ] **Step 3: Implement.** In `Config.swift` add the type above `TeleprompterConfig`:

```swift
/// A context the user picked before: a vault-relative folder and its prompt.
public struct RecentContext: Codable, Equatable, Sendable {
    public var folder: String
    public var prompt: String
    public init(folder: String, prompt: String) { self.folder = folder; self.prompt = prompt }
}
```

Add the stored properties after `recorderSupportDir`:

```swift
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
```

Extend `init(from:)`:

```swift
        vaultPath = try c.decodeIfPresent(String.self, forKey: .vaultPath) ?? d.vaultPath
        claudeBinary = try c.decodeIfPresent(String.self, forKey: .claudeBinary) ?? d.claudeBinary
        rgBinary = try c.decodeIfPresent(String.self, forKey: .rgBinary) ?? d.rgBinary
        suggestionModel = try c.decodeIfPresent(String.self, forKey: .suggestionModel) ?? d.suggestionModel
        contextCapBytes = try c.decodeIfPresent(Int.self, forKey: .contextCapBytes) ?? d.contextCapBytes
        transcriptWindowSeconds = try c.decodeIfPresent(Int.self, forKey: .transcriptWindowSeconds) ?? d.transcriptWindowSeconds
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? d.hotkey
        recentContexts = try c.decodeIfPresent([RecentContext].self, forKey: .recentContexts) ?? d.recentContexts
```

Add the methods:

```swift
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
```

- [ ] **Step 4: Run.** Expected: all pass.
- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: config keys for suggestions"`

---

### Task 2: Obsidian vaults and links

**Files:**
- Create: `Sources/TeleprompterCore/ObsidianVaults.swift`
- Test: `Sources/TeleprompterTests/ObsidianVaultsTests.swift`, `main.swift`

- [ ] **Step 1: Failing test**

```swift
import Foundation
import TeleprompterCore

func obsidianVaultsTests() {
    suite("ObsidianVaults") {
        let json = Data(#"""
        {"vaults":{
          "a":{"path":"/Users/me/Vaults/agent-vault","ts":1796309425248},
          "b":{"path":"/Users/me/OneDrive/Eugene's vault","ts":1783326102306,"open":true}},
         "cli":true}
        """#.utf8)
        let vaults = ObsidianVaults.parse(json)
        expectEqual(vaults.map(\.name), ["agent-vault", "Eugene's vault"], "most recently used first")
        expectEqual(vaults.last?.path, "/Users/me/OneDrive/Eugene's vault")
        expectEqual(ObsidianVaults.parse(Data("nope".utf8)), [])

        let url = ObsidianVaults.openURL(vaultPath: "/Users/me/OneDrive/Eugene's vault",
                                         notePath: "Projects/Q4 plan & risks.md")
        expectEqual(url?.absoluteString,
                    "obsidian://open?vault=Eugene's%20vault&file=Projects/Q4%20plan%20%26%20risks")
    }
}
```

Register `obsidianVaultsTests()` in `main.swift`, before the integration suite.

- [ ] **Step 2: Run.** Expected: build error, `cannot find 'ObsidianVaults'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/ObsidianVaults.swift`:

```swift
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
```

- [ ] **Step 4: Run.** Expected: all pass. If the URL string differs only in how `'` is escaped, check that Obsidian opens both forms (Task 13). Then accept whatever `URLComponents` produces and update the expectation, with a comment.
- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: Obsidian vault list and open links"`

---

### Task 3: ContextStore

**Files:**
- Create: `Sources/TeleprompterCore/ContextStore.swift`
- Test: `Sources/TeleprompterTests/ContextStoreTests.swift`, `main.swift`

- [ ] **Step 1: Failing test**

```swift
import Foundation
import TeleprompterCore

/// A throwaway vault: [vault-relative path: contents].
func makeVault(_ files: [String: String]) throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tpvault-\(UUID().uuidString)")
    for (rel, text) in files {
        let url = root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    return root
}

func contextStoreTests() {
    suite("ContextStore") {
        let vault = try makeVault([
            "Projects/Acme/_prompt.md": "Goal: agree the test scope.",
            "Projects/Acme/a.md": "Alpha note",
            "Projects/Acme/sub/b.md": "Beta note",
            "Projects/Acme/image.png": "binary",
            "Projects/Acme/.hidden.md": "skip me",
            "Projects/Other/c.md": "not in context",
        ])
        defer { try? FileManager.default.removeItem(at: vault) }
        let folder = vault.appendingPathComponent("Projects/Acme")

        let b = try ContextStore.load(folder: folder, vaultRoot: vault, capBytes: 10_000)
        expectEqual(b.notes.map(\.path), ["Projects/Acme/a.md", "Projects/Acme/sub/b.md"], "sorted, .md only, no hidden, no _prompt")
        expectEqual(b.notes.first?.text, "Alpha note")
        expectEqual(b.promptFromFolder, "Goal: agree the test scope.")
        expectEqual(b.truncated, false)
        expectEqual(b.folder, "Projects/Acme")

        // Cap: whole notes until the cap; the first note alone is cut to fit.
        let capped = try ContextStore.load(folder: folder, vaultRoot: vault, capBytes: 12)
        expectEqual(capped.notes.map(\.path), ["Projects/Acme/a.md"])
        expectEqual(capped.truncated, true)
        let tiny = try ContextStore.load(folder: folder, vaultRoot: vault, capBytes: 5)
        expectEqual(tiny.notes.first?.text, "Alpha")
        expectEqual(tiny.truncated, true)

        expectEqual(ContextBundle.empty.notes, [])
    }
}
```

Register `contextStoreTests()`.

- [ ] **Step 2: Run.** Expected: build error, `cannot find 'ContextStore'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/ContextStore.swift`:

```swift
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
        let root = vaultRoot.resolvingSymlinksInPath().standardizedFileURL.path
        func rel(_ url: URL) -> String {
            let p = url.resolvingSymlinksInPath().standardizedFileURL.path
            return p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : url.lastPathComponent
        }
        let fm = FileManager.default
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [.skipsHiddenFiles]) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var files: [URL] = []
        var prompt: String?
        for case let url as URL in e where url.pathExtension.lowercased() == "md" {
            if url.lastPathComponent == promptFile, url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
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
                let head = String(decoding: Array(text.utf8.prefix(capBytes)), as: UTF8.self)
                notes.append(ContextNote(path: rel(url), text: head))
            }
            break
        }
        return ContextBundle(folder: rel(folder), notes: notes, truncated: truncated, promptFromFolder: prompt)
    }
}
```

- [ ] **Step 4: Run.** Expected: all pass. The temp dir lives under `/var/folders`, which is symlinked to `/private/var/...`. `resolvingSymlinksInPath()` on both sides is what keeps `rel` correct. If paths still come out absolute, print them before changing anything.
- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: load the context folder's notes"`

---

### Task 4: VaultSearch

**Files:**
- Create: `Sources/TeleprompterCore/VaultSearch.swift`
- Test: `Sources/TeleprompterTests/VaultSearchTests.swift`, `main.swift`

- [ ] **Step 1: Failing test**

```swift
import Foundation
import TeleprompterCore

func vaultSearchTests() {
    suite("VaultSearch") {
        // Terms: from the recent lines, no stop words or short words or numbers,
        // rarest in the window first, then most recent.
        let recent = ["So what about the Kafka cluster?", "We need the deployment timeline for Kafka."]
        let window = recent.joined(separator: " ") + " deployment deployment"
        let terms = VaultSearch.queryTerms(recent: recent, window: window, limit: 3)
        expectEqual(terms, ["timeline", "cluster", "kafka"])

        let vault = try makeVault([
            "Projects/Acme/ctx.md": "kafka timeline in context folder",
            "Tech/kafka.md": "Kafka cluster sizing\nline2\nline3\nThe deployment timeline is Q1\nline5",
            "Tech/other.md": "nothing relevant",
            "Notes/one.md": "timeline only",
            ".obsidian/workspace.md": "kafka timeline cluster",
        ])
        defer { try? FileManager.default.removeItem(at: vault) }

        let hits = VaultSearch.search(terms: ["kafka", "timeline", "cluster"], vault: vault.path,
                                      excludeFolder: "Projects/Acme", rgBinary: "/opt/homebrew/bin/rg")
        expectEqual(hits.map(\.path), ["Tech/kafka.md", "Notes/one.md"],
                    "ranked by distinct terms; context folder and .obsidian excluded")
        expectEqual(hits.first?.score, 3)
        expect(hits.first?.text.contains("Kafka cluster sizing") == true, "snippet around the first match")

        // Missing rg or empty terms: no results, no crash.
        expectEqual(VaultSearch.search(terms: ["x"], vault: vault.path, excludeFolder: nil, rgBinary: "/nope/rg"), [])
        expectEqual(VaultSearch.search(terms: [], vault: vault.path, excludeFolder: nil, rgBinary: "/opt/homebrew/bin/rg"), [])
    }
}
```

Check the term arithmetic before running:
- Candidates from `recent`, in order: what, about, kafka, cluster, need, deployment, timeline, kafka. Words under 4 chars and stop words ("what", "about", "need") are dropped.
- Counts in the window: kafka 2, cluster 1, deployment 3, timeline 1.
- Sorted by count ascending, ties broken by last occurrence (most recent first): timeline (1, last seen at line 2), cluster (1, line 1), kafka (2), deployment (3).
- `limit: 3` gives `["timeline", "cluster", "kafka"]`.

Register `vaultSearchTests()`.

- [ ] **Step 2: Run.** Expected: build error, `cannot find 'VaultSearch'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/VaultSearch.swift`:

```swift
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

    public static func rgArguments(terms: [String], vault: String, excludeFolder: String?) -> [String] {
        var args = ["--json", "-i", "-F", "--max-count", "20", "--max-columns", "300",
                    "--glob", "*.md", "--glob", "!.obsidian/**"]
        if let ex = excludeFolder, !ex.isEmpty { args += ["--glob", "!\(ex)/**"] }
        for t in terms { args += ["-e", t] }
        return args + [vault]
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
        return String(lines[lo..<hi].joined(separator: "\n").prefix(800))
    }

    /// Top `limit` notes by distinct terms matched, each with a snippet around
    /// its first match. rg is killed after `timeout`; whatever it printed by
    /// then is used. Never throws: no rg or no terms → [].
    public static func search(terms: [String], vault: String, excludeFolder: String?,
                              rgBinary: String, timeout: TimeInterval = 1.5, limit: Int = 5) -> [VaultSnippet] {
        guard !terms.isEmpty, FileManager.default.isExecutableFile(atPath: rgBinary) else { return [] }
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent("tp-rg-\(UUID().uuidString).json")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: outURL) }
        guard let out = try? FileHandle(forWritingTo: outURL) else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: rgBinary)
        p.arguments = rgArguments(terms: terms, vault: vault, excludeFolder: excludeFolder)
        p.currentDirectoryURL = URL(fileURLWithPath: vault)
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); p.waitUntilExit() }
        try? out.close()

        let root = URL(fileURLWithPath: vault).resolvingSymlinksInPath().standardizedFileURL.path
        func rel(_ path: String) -> String {
            let abs = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: vault))
                .resolvingSymlinksInPath().standardizedFileURL.path
            return abs.hasPrefix(root + "/") ? String(abs.dropFirst(root.count + 1)) : path
        }
        var byFile: [String: (terms: Set<String>, first: Int, abs: String)] = [:]
        for m in parseMatches((try? Data(contentsOf: outURL)) ?? Data()) {
            let key = rel(m.path)
            var e = byFile[key] ?? ([], m.line, m.path)
            e.terms.formUnion(m.terms)
            e.first = min(e.first, m.line)
            byFile[key] = e
        }
        return byFile
            .sorted { $0.value.terms.count != $1.value.terms.count ? $0.value.terms.count > $1.value.terms.count : $0.key < $1.key }
            .prefix(limit)
            .map { key, e in
                let absPath = e.abs.hasPrefix("/") ? e.abs : (vault as NSString).appendingPathComponent(e.abs)
                return VaultSnippet(path: key, score: e.terms.count, text: snippet(file: absPath, line: e.first))
            }
    }
}
```

- [ ] **Step 4: Run.** Expected: all pass. If `excludeFolder` isn't excluded, rg matches globs relative to the search path, so pass the vault as `.` with `currentDirectoryURL` set to the vault. Fix `rgArguments` and `rel()` together, and report the change.
- [ ] **Step 5: Real-vault smoke check (manual, read-only).** Time one search against the real vault:

```bash
time /opt/homebrew/bin/rg --json -i -F --glob '*.md' --glob '!.obsidian/**' -e kafka -e timeline "$HOME/Library/CloudStorage/OneDrive-EPAM/Eugene's vault" | wc -l
```

Expected: well under 1.5 s (about 370 notes, all local). Record the time in the commit message.
- [ ] **Step 6: Commit** `git add Sources && git commit -m "feat: vault keyword search with ripgrep"`

---

### Task 5: QuestionTrigger

**Files:**
- Create: `Sources/TeleprompterCore/QuestionTrigger.swift`
- Test: `Sources/TeleprompterTests/QuestionTriggerTests.swift`, `main.swift`

The trigger works on `TextDelta`s (appended text), because WLK lines grow in place. A question is a completed sentence ending in `?` on `others` (or `room`). It fires once `others` has been quiet for 2 s, so a multi-sentence question fires once, after it ends. A question word alone does not count. The app calls `tick(now:)` every 0.5 s.

- [ ] **Step 1: Failing test**

```swift
import Foundation
import TeleprompterCore

func questionTriggerTests() {
    suite("QuestionTrigger") {
        let t0 = Date(timeIntervalSince1970: 1_796_720_400)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var q = QuestionTrigger()

        // Statement only: never fires.
        q.observe(TextDelta(track: .others, text: "Is the deploy done.", at: 0), now: at(0))
        expectEqual(q.tick(now: at(5)), nil, "question word without ? does not count")

        // Question split across deltas, then more speech: fires 2 s after the last Others text.
        q.observe(TextDelta(track: .others, text: " And how big is the", at: 0), now: at(10))
        q.observe(TextDelta(track: .others, text: " Kafka cluster? Roughly", at: 0), now: at(11))
        expectEqual(q.tick(now: at(12)), nil, "still talking")
        q.observe(TextDelta(track: .others, text: " speaking.", at: 0), now: at(12.5))
        expectEqual(q.tick(now: at(14)), nil, "1.5 s quiet")
        expectEqual(q.tick(now: at(14.5)), "And how big is the Kafka cluster?")
        expectEqual(q.tick(now: at(20)), nil, "fires once")

        // You speaking does not trigger, and does not block.
        q.observe(TextDelta(track: .you, text: "Can I ask something?", at: 0), now: at(30))
        expectEqual(q.tick(now: at(40)), nil)

        // Two questions in one burst → the latest one.
        q.observe(TextDelta(track: .others, text: " Who owns it? When does it ship?", at: 0), now: at(50))
        expectEqual(q.tick(now: at(52)), "When does it ship?")

        // Mic-only rooms count as the other side.
        q.observe(TextDelta(track: .room, text: "Any blockers?", at: 0), now: at(60))
        expectEqual(q.tick(now: at(62)), "Any blockers?")

        q.observe(TextDelta(track: .others, text: "Ready?", at: 0), now: at(70))
        q.reset()
        expectEqual(q.tick(now: at(80)), nil, "reset clears pending")
    }
}
```

Register `questionTriggerTests()`.

- [ ] **Step 2: Run.** Expected: build error, `cannot find 'QuestionTrigger'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/QuestionTrigger.swift`:

```swift
import Foundation

/// Decides when the other side has asked a question. Feed it every appended
/// piece of text; call `tick` periodically. Returns the question once, after
/// `quiet` seconds without further text from the other side.
public struct QuestionTrigger: Sendable {
    public static let quiet: TimeInterval = 2
    private var tail = ""                  // recent other-side text
    private var pending: String?
    private var lastOtherAt: Date?

    public init() {}

    public mutating func observe(_ d: TextDelta, now: Date) {
        guard d.track == .others || d.track == .room else { return }
        tail += d.text
        if tail.count > 600 { tail = String(tail.suffix(600)) }
        lastOtherAt = now
        guard d.text.contains("?") else { return }
        // The latest completed sentence that ends with "?".
        guard let qEnd = tail.lastIndex(of: "?") else { return }
        let upTo = String(tail[...qEnd])
        if let question = Timeline.sentences(upTo).last, question.hasSuffix("?") {
            pending = question
        }
    }

    public mutating func tick(now: Date) -> String? {
        guard let q = pending, let last = lastOtherAt, now.timeIntervalSince(last) >= Self.quiet else { return nil }
        pending = nil
        return q
    }

    public mutating func reset() {
        tail = ""; pending = nil; lastOtherAt = nil
    }
}
```

- [ ] **Step 4: Run.** Expected: all pass. Check the case "And how big is the Kafka cluster? Roughly speaking.":
  - The tail before it is "Is the deploy done. And how big is the Kafka cluster? Roughly".
  - `upTo` ends at "?", so its last sentence is "And how big is the Kafka cluster?". "Is the deploy done." is a separate, earlier sentence.
- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: detect questions from the other side"`

---

### Task 6: PromptBuilder and SuggestionParser

**Files:**
- Create: `Sources/TeleprompterCore/PromptBuilder.swift`, `Sources/TeleprompterCore/SuggestionParser.swift`
- Test: `Sources/TeleprompterTests/SuggestionPromptTests.swift`, `main.swift`

- [ ] **Step 1: Failing test**

```swift
import Foundation
import TeleprompterCore

func suggestionPromptTests() {
    suite("PromptBuilder") {
        let ctx = ContextBundle(folder: "Projects/Acme",
                                notes: [ContextNote(path: "Projects/Acme/a.md", text: "Alpha facts")],
                                truncated: false, promptFromFolder: nil)
        let snippets = [VaultSnippet(path: "Tech/kafka.md", score: 2, text: "Kafka cluster: 3 brokers")]
        let utterances = [
            Utterance(track: .others, start: 10, end: 12, text: "Old remark."),
            Utterance(track: .you, start: 400, end: 401, text: "Hello."),
            Utterance(track: .others, start: 402, end: 404, text: "How big is the cluster?"),
        ]
        let r = PromptBuilder.build(trigger: .question("How big is the cluster?"),
                                    contextPrompt: "Agree test scope with the client.",
                                    context: ctx, snippets: snippets, transcript: utterances,
                                    windowSeconds: 300)
        expect(r.system.contains("\"answers\""), "system prompt states the JSON contract")
        expect(r.input.contains("Agree test scope with the client."))
        expect(r.input.contains("## Projects/Acme/a.md\nAlpha facts"))
        expect(r.input.contains("## Tech/kafka.md\nKafka cluster: 3 brokers"))
        expect(r.input.contains("You: Hello."))
        expect(r.input.contains("Others: How big is the cluster?"))
        expect(!r.input.contains("Old remark."), "outside the 300 s window ending at the latest line")
        expect(r.input.contains("The other side just asked: \"How big is the cluster?\""))
        expectEqual(r.allowedNotes, ["Projects/Acme/a.md", "Tech/kafka.md"])

        let manual = PromptBuilder.build(trigger: .manual, contextPrompt: "", context: .empty,
                                         snippets: [], transcript: [], windowSeconds: 300)
        expect(manual.input.contains("No question was detected"), "manual trigger wording")
    }

    suite("SuggestionParser") {
        let allowed: Set<String> = ["Tech/kafka.md"]
        // Spike shape: items as {"text": …}, wrapped in prose and a code fence.
        let out = """
        Here you go:
        ```json
        {"answers":[{"text":"Three brokers {per AZ}."}],"questions":["Who owns the upgrade?"],
         "facts":[{"text":"Cluster runs Kafka 3.6","note":"Tech/kafka"},{"text":"Invented","note":"Made/up.md"}]}
        ```
        """
        let s = SuggestionParser.parse(out, allowedNotes: allowed)
        expectEqual(s.answers, ["Three brokers {per AZ}."], "braces inside strings don't break extraction")
        expectEqual(s.questions, ["Who owns the upgrade?"])
        expectEqual(s.facts, [Fact(text: "Cluster runs Kafka 3.6", note: "Tech/kafka.md"),
                              Fact(text: "Invented", note: nil)], "unknown note → no link; missing .md tolerated")
        expectEqual(s.raw, nil)

        let four = #"{"answers":["a","b","c","d"],"questions":[],"facts":[]}"#
        expectEqual(SuggestionParser.parse(four, allowedNotes: []).answers.count, 3, "max three")

        let garbage = SuggestionParser.parse("I could not find anything useful.", allowedNotes: [])
        expectEqual(garbage.answers, ["I could not find anything useful."], "raw text shown in Answers")
        expectEqual(garbage.raw, "I could not find anything useful.")
    }
}
```

Register `suggestionPromptTests()`.

- [ ] **Step 2: Run.** Expected: build errors for `PromptBuilder` and `SuggestionParser`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/PromptBuilder.swift`:

```swift
import Foundation

public enum SuggestionTrigger: Equatable, Sendable {
    case question(String)
    case manual

    public var label: String {
        switch self { case .question(let q): "Q: \(q)"; case .manual: "manual" }
    }
}

public struct SuggestionRequest: Equatable, Sendable {
    public var system: String
    public var input: String
    /// Note paths the model was shown; only these may become links.
    public var allowedNotes: Set<String>
}

public enum PromptBuilder {
    public static let system = """
    You are a live assistant for the user during a call. The user is "You"; \
    everyone else is "Others". You get the user's goal for the conversation, \
    their notes, related notes from their knowledge base, and the latest part \
    of the conversation.

    Reply with ONLY one JSON object, no prose, no code fence:
    {"answers": [string], "questions": [string], "facts": [{"text": string, "note": string|null}]}

    - "answers": up to 3 things the user could say now in reply to what the \
    other side just asked. Concrete, grounded in the notes when possible.
    - "questions": up to 3 good follow-up questions the user could ask next, \
    serving the stated goal.
    - "facts": up to 3 short facts from the notes that matter right now; \
    "note" is the exact note path (as given after "## ") the fact came from, \
    or null.

    Each item is at most two short sentences, in English, ready to say aloud. \
    Use only what the notes and conversation support; if the notes don't cover \
    something, say so briefly in the answer rather than inventing details. \
    Ignore transcription noise and filler. Empty lists are fine.
    """

    public static func build(trigger: SuggestionTrigger, contextPrompt: String, context: ContextBundle,
                             snippets: [VaultSnippet], transcript: [Utterance],
                             windowSeconds: Double) -> SuggestionRequest {
        var parts: [String] = []
        let goal = contextPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append("# Conversation goal\n" + (goal.isEmpty ? "(none given)" : goal))
        if !context.notes.isEmpty {
            parts.append("# Context notes\n" + context.notes.map { "## \($0.path)\n\($0.text)" }.joined(separator: "\n\n"))
        }
        if !snippets.isEmpty {
            parts.append("# Related notes from the knowledge base\n"
                         + snippets.map { "## \($0.path)\n\($0.text)" }.joined(separator: "\n\n"))
        }
        parts.append("# Conversation (latest \(Int(windowSeconds / 60)) min)\n"
                     + transcriptText(transcript, windowSeconds: windowSeconds))
        switch trigger {
        case .question(let q): parts.append("# Now\nThe other side just asked: \"\(q)\"")
        case .manual: parts.append("# Now\nNo question was detected; the user asked for help with what is most useful at this point.")
        }
        let allowed = Set(context.notes.map(\.path)).union(snippets.map(\.path))
        return SuggestionRequest(system: system, input: parts.joined(separator: "\n\n"), allowedNotes: allowed)
    }

    /// Turns within `windowSeconds` of the latest utterance end, labelled.
    public static func transcriptText(_ utterances: [Utterance], windowSeconds: Double) -> String {
        guard let latest = utterances.map(\.end).max() else { return "(nothing yet)" }
        let from = latest - windowSeconds
        let lines = Timeline.turns(utterances.filter { $0.end >= from })
            .filter { $0.time >= from }
            .map { "\($0.track.label): \($0.text)" }
        return lines.isEmpty ? "(nothing yet)" : lines.joined(separator: "\n")
    }
}
```

`Sources/TeleprompterCore/SuggestionParser.swift`:

```swift
import Foundation

public struct Fact: Equatable, Sendable {
    public var text: String
    public var note: String?
    public init(text: String, note: String?) { self.text = text; self.note = note }
}

public struct Suggestion: Equatable, Sendable {
    public var answers: [String]
    public var questions: [String]
    public var facts: [Fact]
    /// Set when the output wasn't JSON; the text is then shown as one answer.
    public var raw: String?
    public init(answers: [String], questions: [String], facts: [Fact], raw: String? = nil) {
        self.answers = answers; self.questions = questions; self.facts = facts; self.raw = raw
    }
}

public enum SuggestionParser {
    public static func parse(_ output: String, allowedNotes: Set<String>) -> Suggestion {
        guard let json = firstJSONObject(output),
              let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            let raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return Suggestion(answers: raw.isEmpty ? [] : [String(raw.prefix(600))], questions: [], facts: [], raw: raw)
        }
        func items(_ key: String) -> [String] {
            (obj[key] as? [Any] ?? []).compactMap { item -> String? in
                if let s = item as? String { return s }
                return (item as? [String: Any])?["text"] as? String
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3).map { $0 }
        }
        func link(_ note: String?) -> String? {
            guard let n = note?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return nil }
            if allowedNotes.contains(n) { return n }
            if allowedNotes.contains(n + ".md") { return n + ".md" }
            return nil
        }
        let facts = (obj["facts"] as? [Any] ?? []).compactMap { item -> Fact? in
            if let s = item as? String { return Fact(text: s, note: nil) }
            guard let d = item as? [String: Any], let t = d["text"] as? String else { return nil }
            return Fact(text: t, note: link(d["note"] as? String))
        }
        return Suggestion(answers: items("answers"), questions: items("questions"), facts: Array(facts.prefix(3)))
    }

    /// The first balanced `{…}`, ignoring braces inside JSON strings.
    static func firstJSONObject(_ s: String) -> String? {
        let chars = Array(s)
        guard let start = chars.firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        for i in start..<chars.count {
            let c = chars[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"": inString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return String(chars[start...i]) }
            default: break
            }
        }
        return nil
    }
}
```

- [ ] **Step 4: Run.** Expected: all pass. Check the window: the latest end is 404, so `from` = 104. "Old remark." ends at 12, which is before 104, so it's excluded.
- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: suggestion prompt and tolerant parser"`

---

### Task 7: ClaudeRunner

**Files:**
- Create: `Sources/TeleprompterCore/ClaudeRunner.swift`
- Test: `Sources/TeleprompterTests/ClaudeRunnerTests.swift`, `main.swift`

- [ ] **Step 1: Failing test** (fake `claude` scripts; the real one is only used in Task 13):

```swift
import Foundation
import TeleprompterCore

private func script(_ body: String) throws -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("fakeclaude-\(UUID().uuidString).sh")
    try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
    chmod(url.path, 0o755)
    return url.path
}

func claudeRunnerTests() async {
    await asyncSuite("ClaudeRunner") {
        let req = SuggestionRequest(system: "SYS", input: "hello input", allowedNotes: [])
        expectEqual(ClaudeRunner.arguments(model: "sonnet", system: "SYS"),
                    ["-p", "--model", "sonnet", "--setting-sources", "project", "--strict-mcp-config",
                     "--tools", "", "--no-session-persistence", "--system-prompt", "SYS"])

        // stdin reaches the process; stdout comes back.
        let echo = try script("cat; echo ' ok'")
        let out = try await ClaudeRunner(binary: echo, model: "m").run(req)
        expectEqual(out.trimmingCharacters(in: .whitespacesAndNewlines), "hello input ok")

        // Non-zero exit → error with a stderr/stdout tail.
        let fail = try script("echo 'Not logged in' ; exit 3")
        do { _ = try await ClaudeRunner(binary: fail, model: "m").run(req); expect(false, "should throw") }
        catch let e as SuggesterError { expectEqual(e, .failed(3, "Not logged in")) }

        // Timeout kills the process.
        let slow = try script("exec sleep 30")
        let t0 = Date()
        do { _ = try await ClaudeRunner(binary: slow, model: "m", timeout: 0.5).run(req); expect(false, "should time out") }
        catch let e as SuggesterError { expectEqual(e, .timedOut) }
        expect(Date().timeIntervalSince(t0) < 5, "returned promptly")

        // Cancellation kills the process.
        let task = Task { try await ClaudeRunner(binary: slow, model: "m").run(req) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        let r = await task.result
        if case .failure(let e as SuggesterError) = r { expectEqual(e, .cancelled) } else { expect(false, "cancelled") }

        // Missing binary.
        do { _ = try await ClaudeRunner(binary: "/nope/claude", model: "m").run(req); expect(false, "missing") }
        catch let e as SuggesterError { expectEqual(e, .claudeMissing("/nope/claude")) }
    }
}
```

Register `await claudeRunnerTests()`.

- [ ] **Step 2: Run.** Expected: build error, `cannot find 'ClaudeRunner'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/ClaudeRunner.swift`:

```swift
import Foundation

public enum SuggesterError: Error, Equatable, CustomStringConvertible {
    case claudeMissing(String)
    case failed(Int32, String)
    case timedOut
    case cancelled

    public var description: String {
        switch self {
        case .claudeMissing(let p): "no claude at \(p) — set \"claudeBinary\" in config.json"
        case .failed(let code, let tail): "claude exited \(code): \(tail)"
        case .timedOut: "claude took too long"
        case .cancelled: "cancelled"
        }
    }
}

public protocol SuggestionRunner: Sendable {
    func run(_ request: SuggestionRequest) async throws -> String
}

/// Runs `claude -p` once: no tools, no MCP, none of the user's hooks or
/// plugins (same flags as hearingaid's Summarizer), cwd in a temp dir so no
/// project settings apply. Input via a temp file on stdin.
public final class ClaudeRunner: SuggestionRunner, @unchecked Sendable {
    private let binary: String
    private let model: String
    private let timeout: TimeInterval

    public init(binary: String, model: String, timeout: TimeInterval = 30) {
        self.binary = TeleprompterConfig.expand(binary)
        self.model = model
        self.timeout = timeout
    }

    public static func arguments(model: String, system: String) -> [String] {
        ["-p", "--model", model, "--setting-sources", "project", "--strict-mcp-config",
         "--tools", "", "--no-session-persistence", "--system-prompt", system]
    }

    public func run(_ request: SuggestionRequest) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: binary) else { throw SuggesterError.claudeMissing(binary) }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("tp-claude-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let inURL = work.appendingPathComponent("in.md"), outURL = work.appendingPathComponent("out.txt"),
            errURL = work.appendingPathComponent("err.txt")
        try request.input.write(to: inURL, atomically: true, encoding: .utf8)
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = Self.arguments(model: model, system: request.system)
        p.currentDirectoryURL = work
        p.standardInput = try FileHandle(forReadingFrom: inURL)
        p.standardOutput = try FileHandle(forWritingTo: outURL)
        p.standardError = try FileHandle(forWritingTo: errURL)

        let box = ProcessBox(p)
        let timer = Task { [timeout] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            if !Task.isCancelled { box.timedOut = true; box.process.terminate() }
        }
        defer { timer.cancel() }

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Int32, Error>) in
                p.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
                do { try p.run() } catch { p.terminationHandler = nil; cont.resume(throwing: error) }
            }
        } onCancel: {
            box.process.terminate()
        }
        if Task.isCancelled { throw SuggesterError.cancelled }
        if box.timedOut { throw SuggesterError.timedOut }
        func tail(_ url: URL) -> String {
            ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
                .split(separator: "\n").suffix(3).joined(separator: " | ")
        }
        guard status == 0 else {
            let msg = tail(errURL).isEmpty ? tail(outURL) : tail(errURL)
            throw SuggesterError.failed(status, msg)
        }
        return (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
    }
}

/// Process isn't Sendable; the timer and cancel handler only call terminate().
private final class ProcessBox: @unchecked Sendable {
    let process: Process
    var timedOut = false
    init(_ p: Process) { process = p }
}
```

- [ ] **Step 4: Run** the suite 3 times. Expected: all pass, with no leftover `sleep 30` processes (`pgrep -f "sleep 30"` is empty afterwards). If terminate leaves the `exec sleep` child running, `exec` replaces the shell, so `terminate()` reaches `sleep` directly. Keep `exec` in the fixtures.
- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: run claude -p for suggestions, cancellable with timeout"`

---

### Task 8: Suggester (in-flight policy) and SuggestionLog

**Files:**
- Create: `Sources/TeleprompterCore/Suggester.swift`, `Sources/TeleprompterCore/SuggestionLog.swift`
- Test: `Sources/TeleprompterTests/SuggesterTests.swift`, `main.swift`

Policy (spec, revised):
- At most one call in flight.
- While an **auto** (question) call runs, further auto triggers collapse into a single pending trigger. It runs when the current call finishes, with a request built at that moment.
- A **manual** trigger pre-empts: it cancels the running call, drops anything pending, and runs at once.

- [ ] **Step 1: Failing test**

```swift
import Foundation
import TeleprompterCore

/// Each run() blocks until the test releases it; records what it was asked.
final class GatedRunner: SuggestionRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var gates: [CheckedContinuation<String, Error>] = []
    private var _inputs: [String] = []
    private var _cancelled = 0
    var inputs: [String] { lock.withLock { _inputs } }
    var cancelled: Int { lock.withLock { _cancelled } }
    var waiting: Int { lock.withLock { gates.count } }

    func run(_ request: SuggestionRequest) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                lock.withLock { _inputs.append(request.input); gates.append(c) }
            }
        } onCancel: {
            lock.withLock {
                _cancelled += 1
                if !gates.isEmpty { gates.removeFirst().resume(throwing: SuggesterError.cancelled) }
            }
        }
    }

    func release(_ output: String) {
        lock.withLock { if !gates.isEmpty { gates.removeFirst().resume(returning: output) } }
    }
}

private func req(_ s: String) -> @Sendable () async -> SuggestionRequest {
    { SuggestionRequest(system: "", input: s, allowedNotes: []) }
}

func suggesterTests() async {
    await asyncSuite("Suggester") {
        let runner = GatedRunner()
        let states = Collector<SuggestionState>()
        let s = Suggester(runner: runner, onState: { states.add($0) })
        let json = #"{"answers":["A"],"questions":[],"facts":[]}"#

        // Auto while busy: collapse into ONE pending, built when it starts.
        await s.request(.question("q1"), build: req("r1"))
        expect(await waitUntil { runner.waiting == 1 })
        await s.request(.question("q2"), build: req("r2"))
        await s.request(.question("q3"), build: req("r3"))
        runner.release(json)
        expect(await waitUntil { runner.waiting == 1 && runner.inputs.count == 2 }, "pending one started")
        expectEqual(runner.inputs, ["r1", "r3"], "q2 collapsed into q3")
        runner.release(json)
        expect(await waitUntil {
            if case .ready(_, .question("q3"), _) = states.items.last { return true }; return false
        })

        // Manual pre-empts the running call and drops pending.
        await s.request(.question("q4"), build: req("r4"))
        expect(await waitUntil { runner.waiting == 1 })
        await s.request(.question("q5"), build: req("r5"))
        await s.request(.manual, build: req("m1"))
        expect(await waitUntil { runner.cancelled == 1 && runner.waiting == 1 })
        expectEqual(runner.inputs.last, "m1")
        runner.release(json)
        expect(await waitUntil {
            if case .ready(let sug, .manual, _) = states.items.last { return sug.answers == ["A"] }; return false
        }, "manual result shown")
        try await Task.sleep(nanoseconds: 100_000_000)
        expect(!runner.inputs.contains("r5"), "pending auto dropped by manual")
        expect(!states.items.contains { if case .failed = $0 { return true }; return false },
               "a pre-empted call is not reported as a failure")

        // Failures surface as .failed.
        final class Failing: SuggestionRunner { func run(_ r: SuggestionRequest) async throws -> String { throw SuggesterError.timedOut } }
        let f = Collector<SuggestionState>()
        let s2 = Suggester(runner: Failing(), onState: { f.add($0) })
        await s2.request(.manual, build: req("x"))
        expect(await waitUntil { f.items.last == .failed("claude took too long") })
    }

    suite("SuggestionLog") {
        let entry = SuggestionLog.entry(trigger: .question("How big?"),
                                        suggestion: Suggestion(answers: ["Three brokers."], questions: ["Who owns it?"],
                                                               facts: [Fact(text: "Kafka 3.6", note: "Tech/kafka.md")]),
                                        at: Date(timeIntervalSince1970: 1_796_720_400), elapsed: 125)
        expect(entry.hasPrefix("## [00:02:05] Q: How big?\n"), entry)
        expect(entry.contains("**Answers**\n- Three brokers.\n"))
        expect(entry.contains("**Ask**\n- Who owns it?\n"))
        expect(entry.contains("**Facts**\n- Kafka 3.6 ([[Tech/kafka]])\n"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tplog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        SuggestionLog.append(entry, folder: dir.path)
        SuggestionLog.append(entry, folder: dir.path)
        let text = try String(contentsOf: dir.appendingPathComponent("suggestions.md"), encoding: .utf8)
        expect(text.hasPrefix("# Suggestions\n"), "header written once")
        expectEqual(text.components(separatedBy: "## [00:02:05]").count - 1, 2)
    }
}
```

Register `await suggesterTests()`.

- [ ] **Step 2: Run.** Expected: build errors for `Suggester`, `SuggestionState` and `SuggestionLog`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/Suggester.swift`:

```swift
import Foundation

public enum SuggestionState: Equatable, Sendable {
    case idle
    case running(SuggestionTrigger)
    case ready(Suggestion, SuggestionTrigger, Date)
    case failed(String)
}

public actor Suggester {
    public typealias Build = @Sendable () async -> SuggestionRequest

    private let runner: SuggestionRunner
    private let onState: @Sendable (SuggestionState) -> Void
    private var task: Task<Void, Never>?
    private var pending: (SuggestionTrigger, Build)?
    private var generation = 0

    public init(runner: SuggestionRunner, onState: @escaping @Sendable (SuggestionState) -> Void) {
        self.runner = runner
        self.onState = onState
    }

    public func request(_ trigger: SuggestionTrigger, build: @escaping Build) {
        switch trigger {
        case .manual:
            pending = nil
            task?.cancel()
            start(trigger, build)
        case .question:
            if task != nil { pending = (trigger, build) } else { start(trigger, build) }
        }
    }

    private func start(_ trigger: SuggestionTrigger, _ build: @escaping Build) {
        generation += 1
        let gen = generation
        onState(.running(trigger))
        let runner = self.runner
        task = Task {
            let request = await build()
            let state: SuggestionState?
            do {
                let out = try await runner.run(request)
                state = .ready(SuggestionParser.parse(out, allowedNotes: request.allowedNotes), trigger, Date())
            } catch SuggesterError.cancelled {
                state = nil
            } catch is CancellationError {
                state = nil
            } catch {
                state = .failed(String(describing: error))
            }
            await self.finished(gen, state)
        }
    }

    private func finished(_ gen: Int, _ state: SuggestionState?) {
        guard gen == generation else { return }      // superseded by a manual request
        task = nil
        if let state { onState(state) }
        if let (t, b) = pending {
            pending = nil
            start(t, b)
        }
    }
}
```

`Sources/TeleprompterCore/SuggestionLog.swift`:

```swift
import Foundation

/// Appends each suggestion set to `<recording folder>/suggestions.md`.
public enum SuggestionLog {
    public static let fileName = "suggestions.md"

    public static func entry(trigger: SuggestionTrigger, suggestion: Suggestion, at: Date, elapsed: Double) -> String {
        let s = max(0, Int(elapsed))
        var out = String(format: "## [%02d:%02d:%02d] ", s / 3600, s / 60 % 60, s % 60) + trigger.label + "\n\n"
        func section(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            out += "**\(title)**\n" + items.map { "- \($0)\n" }.joined() + "\n"
        }
        section("Answers", suggestion.answers)
        section("Ask", suggestion.questions)
        section("Facts", suggestion.facts.map { f in
            guard let n = f.note else { return f.text }
            return "\(f.text) ([[\(n.hasSuffix(".md") ? String(n.dropLast(3)) : n)]])"
        })
        return out
    }

    /// Best effort: a failure to log never affects the UI.
    public static func append(_ entry: String, folder: String) {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(fileName)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? "# Suggestions\n\n".write(to: url, atomically: true, encoding: .utf8)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(entry.utf8))
    }
}
```

- [ ] **Step 4: Run** the suite 3 times. Expected: all pass. If the "q2 collapsed" check is flaky, `request` is an actor call and runs in order. The only async gap is the runner registering its gate, which `waitUntil` covers.
- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: Suggester policy and suggestions.md log"`

---

### Task 9: Hotkey parsing and Carbon registration

**Files:**
- Create: `Sources/TeleprompterCore/Hotkey.swift`, `Sources/Teleprompter/GlobalHotkey.swift`
- Test: `Sources/TeleprompterTests/HotkeyTests.swift`, `main.swift`

- [ ] **Step 1: Failing test**

```swift
import TeleprompterCore

func hotkeyTests() {
    suite("Hotkey") {
        expectEqual(Hotkey.parse("ctrl+opt+space"), HotkeySpec(keyCode: 49, modifiers: 4096 | 2048))
        expectEqual(Hotkey.parse("Cmd+Shift+T"), HotkeySpec(keyCode: 17, modifiers: 256 | 512))
        expectEqual(Hotkey.parse("space"), nil, "needs a modifier")
        expectEqual(Hotkey.parse("ctrl+opt+banana"), nil)
    }
}
```

Register `hotkeyTests()`.

- [ ] **Step 2: Run.** Expected: build error, `cannot find 'Hotkey'`.

- [ ] **Step 3: Implement** `Sources/TeleprompterCore/Hotkey.swift`:

```swift
/// A global hotkey in Carbon terms (virtual key code + modifier mask).
public struct HotkeySpec: Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }
}

public enum Hotkey {
    // Carbon modifier masks (cmdKey, shiftKey, optionKey, controlKey).
    static let mods: [String: UInt32] = ["cmd": 256, "command": 256, "shift": 512,
                                         "opt": 2048, "option": 2048, "alt": 2048,
                                         "ctrl": 4096, "control": 4096]
    // ANSI virtual key codes.
    static let keys: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
        "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, "space": 49, "return": 36,
    ]

    /// "ctrl+opt+space" → spec. Requires at least one modifier.
    public static func parse(_ s: String) -> HotkeySpec? {
        let parts = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, let key = keys[keyName], parts.count >= 2 else { return nil }
        var mask: UInt32 = 0
        for m in parts.dropLast() {
            guard let v = mods[m] else { return nil }
            mask |= v
        }
        return HotkeySpec(keyCode: key, modifiers: mask)
    }
}
```

`Sources/Teleprompter/GlobalHotkey.swift`. `RegisterEventHotKey` needs no Accessibility permission:

```swift
import Carbon
import TeleprompterCore

/// One process-wide hotkey. The handler runs on the main thread.
@MainActor
final class GlobalHotkey {
    private var ref: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    nonisolated(unsafe) private static var action: (() -> Void)?

    /// Returns false if the combination is taken or invalid.
    @discardableResult
    func register(_ spec: HotkeySpec, action: @escaping () -> Void) -> Bool {
        unregister()
        Self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { GlobalHotkey.action?() }
            return noErr
        }, 1, &type, nil, &handlerRef)
        let id = EventHotKeyID(signature: OSType(0x5450_5254), id: 1)   // 'TPRT'
        let status = RegisterEventHotKey(spec.keyCode, spec.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        return status == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
        ref = nil; handlerRef = nil
    }
}
```

- [ ] **Step 4: Run** the tests, then `swift build`. Expected: tests pass and the app target compiles.
- [ ] **Step 5: Commit** `git add Sources && git commit -m "feat: global hotkey"`

---

### Task 10: App wiring: context sheet, cards, triggers

**Files:**
- Create: `Sources/Teleprompter/ContextSheet.swift`, `Sources/Teleprompter/SuggestionCards.swift`
- Modify: `Sources/Teleprompter/AppModel.swift`, `Sources/Teleprompter/ContentView.swift`

Read the current `AppModel.swift` and `ContentView.swift` first; they come from stage 2, Task 11. The code below shows the **additions**. Merge them in, keeping stage 2 behaviour intact.

- [ ] **Step 1: AppModel additions.** Add `import AppKit` if it is missing. Then add these properties:

```swift
    // Stage 3
    @Published var vaultPath: String?
    @Published var contextFolder: String = ""          // vault-relative
    @Published var contextPrompt: String = ""
    @Published var context: ContextBundle = .empty
    @Published var suggestion: SuggestionState = .idle
    @Published var hotkeyProblem: String?
    @Published var showContextSheet = false
    private(set) var utterances: [Utterance] = []
    private var trigger = QuestionTrigger()
    private var suggester: Suggester?
    private let hotkey = GlobalHotkey()
    private var triggerTimer: Timer?
    private var recordingFolder: String?
    private var recordingStartedAt: Date?
    private var settings = TeleprompterConfig.load()     // mutable copy for recents/vault
```

In `start()`, keep the existing code, but change the `LiveTranscriber` callbacks so they also keep `utterances` and feed the trigger:

```swift
            onUtterances: { utterances in
                let turns = Timeline.turns(utterances)
                Task { @MainActor [weak self] in self?.utterances = utterances; self?.turns = turns }
            },
            onDelta: { delta in
                Task { @MainActor [weak self] in self?.trigger.observe(delta, now: Date()) }
            },
```

Then append to `start()`:

```swift
        vaultPath = settings.vaultPath ?? ObsidianVaults.load().first?.path
        if let recent = settings.recentContexts.first { applyContext(folder: recent.folder, prompt: recent.prompt) }
        suggester = Suggester(runner: ClaudeRunner(binary: config.claudeBinary, model: config.suggestionModel)) { state in
            Task { @MainActor [weak self] in self?.suggestionChanged(state) }
        }
        if let spec = Hotkey.parse(config.hotkey) {
            if !hotkey.register(spec, action: { [weak self] in self?.suggestNow() }) {
                hotkeyProblem = "hotkey \(config.hotkey) is taken — set \"hotkey\" in config.json"
            }
        } else {
            hotkeyProblem = "can't parse hotkey \"\(config.hotkey)\""
        }
        triggerTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickTrigger() }
        }
```

In `apply(_ e: LiveEvent)`, track the recording:

```swift
        case "started":
            if recordingFolder != e.folder { trigger.reset(); suggestion = .idle }
            recordingFolder = e.folder
            recordingStartedAt = e.startedDate
```

Keep the existing `recorder = …` assignments next to these lines. Then add the methods:

```swift
    func applyContext(folder: String, prompt: String) {
        contextFolder = folder
        contextPrompt = prompt
        guard let vault = vaultPath, !folder.isEmpty else { context = .empty; return }
        let root = URL(fileURLWithPath: vault)
        do {
            context = try ContextStore.load(folder: root.appendingPathComponent(folder), vaultRoot: root,
                                            capBytes: config.contextCapBytes)
            if contextPrompt.isEmpty, let p = context.promptFromFolder { contextPrompt = p }
            lastError = nil
        } catch {
            context = .empty
            lastError = "can't read context folder \(folder): \(error.localizedDescription)"
        }
        settings.vaultPath = vault
        settings.remember(RecentContext(folder: folder, prompt: contextPrompt))
        if let err = settings.save() { lastError = "can't save config: \(err.localizedDescription)" }
    }

    func suggestNow() { requestSuggestion(.manual) }

    private func tickTrigger() {
        if let q = trigger.tick(now: Date()) { requestSuggestion(.question(q)) }
    }

    private func requestSuggestion(_ t: SuggestionTrigger) {
        guard let suggester else { return }
        // Snapshot everything the build needs; the build runs off the main actor.
        let utterances = self.utterances, context = self.context, prompt = self.contextPrompt
        let vault = self.vaultPath, cfg = self.config
        let recent = Array(Timeline.turns(utterances).suffix(3).map(\.text))
        Task {
            await suggester.request(t) {
                let window = PromptBuilder.transcriptText(utterances, windowSeconds: Double(cfg.transcriptWindowSeconds))
                let terms = VaultSearch.queryTerms(recent: recent, window: window)
                let snippets = vault.map {
                    VaultSearch.search(terms: terms, vault: $0, excludeFolder: context.folder.isEmpty ? nil : context.folder,
                                       rgBinary: cfg.rgBinary)
                } ?? []
                return PromptBuilder.build(trigger: t, contextPrompt: prompt, context: context, snippets: snippets,
                                           transcript: utterances, windowSeconds: Double(cfg.transcriptWindowSeconds))
            }
        }
    }

    private func suggestionChanged(_ state: SuggestionState) {
        suggestion = state
        guard case .ready(let s, let t, let at) = state, let folder = recordingFolder else { return }
        let elapsed = recordingStartedAt.map { at.timeIntervalSince($0) } ?? 0
        let entry = SuggestionLog.entry(trigger: t, suggestion: s, at: at, elapsed: elapsed)
        Task.detached { SuggestionLog.append(entry, folder: folder) }
    }

    func openNote(_ path: String) {
        guard let vault = vaultPath, let url = ObsidianVaults.openURL(vaultPath: vault, notePath: path) else { return }
        NSWorkspace.shared.open(url)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
```

In `shutdown()`, add `hotkey.unregister(); triggerTimer?.invalidate()`.

When WLK becomes ready, call `resetBackoff()` on the transcriber. This lifts a per-track latch left after a WLK restart. If stage 2 Task 11 did not already do it, change the `WLKService` state callback to:

```swift
        let service = WLKService(config: config) { state in
            Task { @MainActor [weak self] in
                self?.wlk = state
                if state == .ready { await self?.transcriberResetBackoff() }
            }
        }
```

with `private func transcriberResetBackoff() async { await transcriber?.resetBackoff() }`.

- [ ] **Step 2: SuggestionCards.** `Sources/Teleprompter/SuggestionCards.swift`:

```swift
import SwiftUI
import TeleprompterCore

struct SuggestionCards: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(header).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if case .running = model.suggestion { ProgressView().controlSize(.small) }
                Button("Suggest") { model.suggestNow() }.help("Also: \(model.config.hotkey)")
            }
            if case .failed(let why) = model.suggestion {
                Text(why).font(.caption).foregroundStyle(.red)
            }
            card("Answers", items: current?.answers ?? [])
            card("Ask", items: current?.questions ?? [])
            facts
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(minWidth: 260)
    }

    private var current: Suggestion? {
        if case .ready(let s, _, _) = model.suggestion { return s }
        return nil
    }

    private var header: String {
        switch model.suggestion {
        case .idle: return model.contextFolder.isEmpty ? "No context — click Context…" : "Context: \(model.contextFolder)"
        case .running(let t): return "Thinking… (\(t.label))"
        case .ready(_, let t, let at): return "\(at.formatted(date: .omitted, time: .standard)) · \(t.label)"
        case .failed: return "Suggestion failed"
        }
    }

    private func card(_ title: String, items: [String]) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items, id: \.self) { item in
                    Text(item).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { model.copy(item) }
                        .help("Click to copy")
                }
                if items.isEmpty { Text("—").foregroundStyle(.tertiary) }
            }
        }
    }

    private var facts: some View {
        GroupBox("Facts") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(current?.facts ?? [], id: \.text) { fact in
                    if let note = fact.note {
                        Button { model.openNote(note) } label: {
                            Text(fact.text).underline().frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain).help("Open \(note) in Obsidian")
                    } else {
                        Text(fact.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if (current?.facts ?? []).isEmpty { Text("—").foregroundStyle(.tertiary) }
            }
        }
    }
}
```

- [ ] **Step 3: ContextSheet.** `Sources/Teleprompter/ContextSheet.swift`:

```swift
import AppKit
import SwiftUI
import TeleprompterCore

struct ContextSheet: View {
    @ObservedObject var model: AppModel
    @State private var folder = ""
    @State private var prompt = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Conversation context").font(.headline)
            Picker("Vault", selection: Binding(get: { model.vaultPath ?? "" }, set: { model.vaultPath = $0 })) {
                ForEach(ObsidianVaults.load(), id: \.path) { Text($0.name).tag($0.path) }
            }
            HStack {
                TextField("Folder (vault-relative)", text: $folder)
                Button("Choose…") { chooseFolder() }
            }
            Text("Prompt — what you want from this conversation").font(.caption)
            TextEditor(text: $prompt).font(.body).frame(minHeight: 80).border(.separator)
            if !recents.isEmpty {
                Text("Recent").font(.caption)
                ForEach(recents, id: \.folder) { r in
                    Button(r.folder) { folder = r.folder; prompt = r.prompt }.buttonStyle(.link)
                }
            }
            if model.context.truncated {
                Text("Context folder is larger than \(model.config.contextCapBytes / 1000) KB — later notes were left out.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Text("\(model.context.notes.count) notes, \(model.context.bytes / 1000) KB").font(.caption)
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Apply") { model.applyContext(folder: folder, prompt: prompt); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 460)
        .onAppear { folder = model.contextFolder; prompt = model.contextPrompt }
    }

    private var recents: [RecentContext] { TeleprompterConfig.load().recentContexts }

    private func chooseFolder() {
        guard let vault = model.vaultPath else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: vault)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let root = URL(fileURLWithPath: vault).resolvingSymlinksInPath().path
        let p = url.resolvingSymlinksInPath().path
        folder = p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : ""
        let promptFile = url.appendingPathComponent(ContextStore.promptFile)
        if prompt.isEmpty, let text = try? String(contentsOf: promptFile, encoding: .utf8) {
            prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
```

- [ ] **Step 4: ContentView layout.** Wrap the existing transcript in an `HSplitView`, with the cards on the right. Add a "Context…" button to the header, show `hotkeyProblem` like `lastError`, and attach the sheet:

```swift
            Divider()
            HSplitView {
                transcript.frame(minWidth: 320)
                SuggestionCards(model: model)
            }
        }
        .frame(minWidth: 640, minHeight: 360)
        .sheet(isPresented: $model.showContextSheet) { ContextSheet(model: model) }
```

In `header`, before the `Follow` toggle, add `Button("Context…") { model.showContextSheet = true }`.

- [ ] **Step 5: Build.** Run `swift build && swift run TeleprompterTests`. Expected: success, with no new warnings.
- [ ] **Step 6: Commit** `git add Sources && git commit -m "feat: suggestion cards, context sheet and triggers in the app"`

---

### Task 11: Spec and README

- [ ] **Step 1: Update the spec** `docs/superpowers/specs/2026-12-08-teleprompter-design.md` to match what was built:
  - Query terms rank rarest in the window first, then most recent.
  - The trigger fires on a `?` from the other side after 2 s of quiet.
  - The Suggester policy: auto triggers collapse, manual pre-empts.
  - `rgBinary` config key; `vaultPath` falls back to the most recent Obsidian vault.
  - `suggestions.md` format.
  - Facts link only to notes the model was given.
- [ ] **Step 2: README.** Add a "Suggestions" section covering:
  - choosing a context (vault, folder, prompt, `_prompt.md`)
  - the auto trigger and the hotkey
  - the three cards (click to copy; facts open in Obsidian)
  - `suggestions.md`
  - the config keys table
  - the privacy note: transcript window, context notes and vault snippets go to Anthropic via `claude -p`; audio and the full vault never do.
- [ ] **Step 3: Commit** `git add docs README.md && git commit -m "docs: suggestions"`

---

### Task 12: Real `claude -p` smoke test (no UI)

- [ ] **Step 1:** Add an opt-in suite `suggestionIntegrationTests()` to `Sources/TeleprompterTests/Integration.swift`, guarded by `TELEPROMPTER_SUGGEST_INTEGRATION=1`. It should:
  - build a request from a fixture context (2 short notes), one fixture vault snippet, and a 6-line transcript ending in an `Others` question;
  - run `ClaudeRunner(binary: "~/.local/bin/claude", model: "sonnet")`;
  - parse the output and print the suggestion and the elapsed time;
  - expect non-empty `answers`, and every fact's `note` either nil or in `allowedNotes`.

  Register it with `await` before `finishTests()`.
- [ ] **Step 2: Run** `TELEPROMPTER_SUGGEST_INTEGRATION=1 swift run TeleprompterTests`. Expected:
  - a valid suggestion in about 5–10 s;
  - output starting with `{` and no preamble, which shows no user hook altered the output style.

  Record the time in the commit message.
- [ ] **Step 3: Commit** `git add Sources && git commit -m "test: opt-in claude -p suggestion smoke test"`

---

### Task 13: Manual end-to-end check with the fake recorder

- [ ] **Step 1:** Run `hearingaid status`. If it says `recording`, stop and ask the user.
- [ ] **Step 2:** Copy a recording so that `suggestions.md` never lands in a real recording folder:

```bash
mkdir -p /tmp/tp-rec && cp ~/Recordings/2026-12-04_13-31-30/{you,others}.m4a /tmp/tp-rec/
echo '{"recorderSupportDir": "/tmp/fake-hearingaid"}' > ~/Library/Application\ Support/teleprompter/config.json
scripts/fake-recorder.py /tmp/tp-rec --seconds 300 &
scripts/make-app.sh && open dist/Teleprompter.app
```

Note that `config.json` is overwritten here. Afterwards, restore any keys the user had set, such as `vaultPath`.

- [ ] **Step 3:** In the app, click **Context…**, then:
  - pick "Eugene's vault";
  - choose a project folder relevant to the recording (ask the user which one if unsure);
  - type a one-line goal;
  - click **Apply**.

  Expected: the note and KB count is shown, and `config.json` now contains `vaultPath` and `recentContexts`.
- [ ] **Step 4:** Wait for the other side to ask a question in the recording. Expected:
  - "Thinking…" appears about 2 s after the question ends;
  - cards fill in within about 10 s;
  - clicking an answer copies it;
  - clicking a linked fact opens the note in Obsidian.
- [ ] **Step 5:** Press ⌃⌥Space while a suggestion is running. Expected: it restarts as `manual`, and only the manual result is shown.
- [ ] **Step 6:** Check `/tmp/tp-rec/suggestions.md`. Expected: one entry per suggestion, with timestamps relative to the recording start.
- [ ] **Step 7:** Stop the fake recorder, quit the app, and restore `config.json` (remove the `recorderSupportDir` override, keep `vaultPath` and recents). Report what was observed, including latencies.
