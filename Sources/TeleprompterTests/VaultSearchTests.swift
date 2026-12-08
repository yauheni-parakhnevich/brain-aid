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

        // A question's own terms come first; recent lines fill the rest.
        let qTerms = VaultSearch.queryTerms(question: "Why did FastLane fail?",
                                            recent: ["Check the current brief for exact figures.", "Why did FastLane fail?"],
                                            window: "brief brief current", limit: 3)
        expectEqual(qTerms, ["fail", "fastlane", "figures"])
        expectEqual(VaultSearch.queryTerms(question: nil, recent: recent, window: window, limit: 3), terms)

        // The snippet sits where the most terms meet, not at the first match.
        let doc = try makeVault([
            "brief.md": "# Kafka brief\nSEALED header\n\n\n\n\n\n\n\nThe Kafka cluster timeline: three brokers by Q1.\nmore",
        ])
        defer { try? FileManager.default.removeItem(at: doc) }
        let best = VaultSearch.search(terms: ["kafka", "cluster", "timeline"], vault: doc.path, excludeFolder: nil,
                                      rgBinary: "/opt/homebrew/bin/rg")
        expect(best.first?.text.contains("three brokers") == true, "snippet at the densest match")
        expect(best.first?.text.contains("# Kafka brief") == false, "not at the header's lone match")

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

        // Glob metacharacters in the excluded folder's name are escaped.
        let odd = try makeVault(["[Old] notes/x.md": "kafka", "Tech/y.md": "kafka"])
        defer { try? FileManager.default.removeItem(at: odd) }
        expectEqual(VaultSearch.search(terms: ["kafka"], vault: odd.path, excludeFolder: "[Old] notes",
                                       rgBinary: "/opt/homebrew/bin/rg").map(\.path), ["Tech/y.md"])

        // The matched line is always in the snippet, even after long lines.
        let long = String(repeating: "x", count: 400)
        let wide = try makeVault([
            "a.md": "\(long)\r\n\(long)\r\n\(long)\r\nthe kafka line\r\nafter",
            // A term deep in a line longer than rg's --max-columns still scores.
            "b.md": String(repeating: "y", count: 1000) + " kafka " + String(repeating: "z", count: 500),
            // 25 lines of one term before a rarer term: both count.
            "c.md": String(repeating: "team\n", count: 25) + "kafka\n",
        ])
        defer { try? FileManager.default.removeItem(at: wide) }
        var wideHits = VaultSearch.search(terms: ["kafka"], vault: wide.path, excludeFolder: nil,
                                          rgBinary: "/opt/homebrew/bin/rg")
        let a = wideHits.first { $0.path == "a.md" }
        expect(a?.text.contains("the kafka line") == true, "match line kept")
        expect(a?.text.contains("\r") == false, "carriage returns stripped")
        expect((a?.text.count ?? 0) <= 800, "snippet stays within 800 characters")
        let b = wideHits.first { $0.path == "b.md" }
        expectEqual(b?.score, 1, "long line still matches")
        expect(b?.text.contains("kafka") == true, "long line snippet shows the match")
        expect((b?.text.count ?? 0) <= 800)
        wideHits = VaultSearch.search(terms: ["kafka", "team"], vault: wide.path, excludeFolder: nil,
                                      rgBinary: "/opt/homebrew/bin/rg")
        expectEqual(wideHits.first { $0.path == "c.md" }?.score, 2, "a rare term after 25 common lines counts")

        // Non-UTF-8 notes are decoded lossily; the hit keeps its snippet.
        let latin = try makeVault([:])
        defer { try? FileManager.default.removeItem(at: latin) }
        try FileManager.default.createDirectory(at: latin, withIntermediateDirectories: true)
        var latin1 = Data([0x63, 0x61, 0x66, 0xE9, 0x20])      // "café " in Latin-1
        latin1.append(contentsOf: Array("kafka notes".utf8))
        try latin1.write(to: latin.appendingPathComponent("latin.md"))
        let latinHits = VaultSearch.search(terms: ["kafka"], vault: latin.path, excludeFolder: nil,
                                           rgBinary: "/opt/homebrew/bin/rg")
        expectEqual(latinHits.map(\.path), ["latin.md"])
        expect(latinHits.first?.text.contains("kafka notes") == true, "lossy snippet")

        // An rg that ignores SIGTERM is killed; search returns soon after the timeout.
        let fakeDir = FileManager.default.temporaryDirectory.appendingPathComponent("tp-fakerg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fakeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fakeDir) }
        let fakeRg = fakeDir.appendingPathComponent("rg")
        try "#!/bin/sh\ntrap '' TERM\nexec sleep 30\n".write(to: fakeRg, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeRg.path)
        let t0 = Date()
        expectEqual(VaultSearch.search(terms: ["kafka"], vault: vault.path, excludeFolder: nil,
                                       rgBinary: fakeRg.path, timeout: 0.2), [])
        let took = Date().timeIntervalSince(t0)
        expect(took < 2, "stubborn rg killed, took \(took) s")

        // Missing rg or empty terms: no results, no crash.
        expectEqual(VaultSearch.search(terms: ["x"], vault: vault.path, excludeFolder: nil, rgBinary: "/nope/rg"), [])
        expectEqual(VaultSearch.search(terms: [], vault: vault.path, excludeFolder: nil, rgBinary: "/opt/homebrew/bin/rg"), [])
    }
}
