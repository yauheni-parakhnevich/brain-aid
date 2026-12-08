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
