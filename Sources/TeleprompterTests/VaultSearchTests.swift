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

        // Glob metacharacters in the excluded folder's name are escaped.
        let odd = try makeVault(["[Old] notes/x.md": "kafka", "Tech/y.md": "kafka"])
        defer { try? FileManager.default.removeItem(at: odd) }
        expectEqual(VaultSearch.search(terms: ["kafka"], vault: odd.path, excludeFolder: "[Old] notes",
                                       rgBinary: "/opt/homebrew/bin/rg").map(\.path), ["Tech/y.md"])

        // Missing rg or empty terms: no results, no crash.
        expectEqual(VaultSearch.search(terms: ["x"], vault: vault.path, excludeFolder: nil, rgBinary: "/nope/rg"), [])
        expectEqual(VaultSearch.search(terms: [], vault: vault.path, excludeFolder: nil, rgBinary: "/opt/homebrew/bin/rg"), [])
    }
}
