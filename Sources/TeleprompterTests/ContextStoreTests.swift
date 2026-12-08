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
        expectEqual(b.searched, false)
        expectEqual(b.files.map(\.relative), ["a.md", "sub/b.md"])
        expectEqual(b.totalBytes, 19)
        expectEqual(b.folder, "Projects/Acme")

        // Over the cap: nothing is sent whole; every note is listed for search.
        let exact = try ContextStore.load(folder: folder, vaultRoot: vault, capBytes: 19)
        expectEqual(exact.searched, false, "exactly at the cap is sent whole")
        let big = try ContextStore.load(folder: folder, vaultRoot: vault, capBytes: 18)
        expectEqual(big.searched, true)
        expectEqual(big.notes, [])
        expectEqual(big.files.map(\.path), ["Projects/Acme/a.md", "Projects/Acme/sub/b.md"])
        expectEqual(big.totalBytes, 19)
        expectEqual(big.promptFromFolder, "Goal: agree the test scope.")

        expectEqual(ContextBundle.empty.notes, [])

        // Inside the vault: notes carry their file; the folder is excluded from vault search.
        expectEqual(b.insideVault, true)
        expectEqual(b.notes.first?.fileURL.resolvingSymlinksInPath().path,
                    vault.appendingPathComponent("Projects/Acme/a.md").resolvingSymlinksInPath().path)
        expectEqual(b.rootURL.resolvingSymlinksInPath().path, vault.resolvingSymlinksInPath().path)
        expectEqual(b.vaultSearchExclude, "Projects/Acme")

        // The vault root itself: folder "" and no exclusion.
        let whole = try ContextStore.load(folder: vault, vaultRoot: vault, capBytes: 10_000)
        expectEqual(whole.folder, "")
        expectEqual(whole.insideVault, true)
        expectEqual(whole.vaultSearchExclude, nil)
        expectEqual(whole.notes.map(\.path), ["Projects/Acme/_prompt.md", "Projects/Acme/a.md",
                                               "Projects/Acme/sub/b.md", "Projects/Other/c.md"],
                    "a subfolder's _prompt.md is an ordinary note")
        expectEqual(whole.promptFromFolder, nil, "_prompt.md only counts at the folder's root")
    }

    suite("ContextStore outside the vault") {
        let vault = try makeVault(["Tech/k.md": "vault note"])
        let outer = try makeVault([
            "Client X/_prompt.md": "Goal: outside.",
            "Client X/a.md": "Alpha",
            "Client X/notes.txt": "Plain notes",
            "Client X/sub/c.markdown": "Gamma",
            "Client X/image.png": "binary",
            "Client X/node_modules/x.md": "skip",
            "Client X/build/z.md": "skip",
            "Client X/.git/y.md": "skip",
            "Client X/.hidden.md": "skip",
        ])
        defer {
            try? FileManager.default.removeItem(at: vault)
            try? FileManager.default.removeItem(at: outer)
        }
        let folder = outer.appendingPathComponent("Client X")
        let b = try ContextStore.load(folder: folder, vaultRoot: vault, capBytes: 10_000)
        expectEqual(b.notes.map(\.path), ["Client X/a.md", "Client X/notes.txt", "Client X/sub/c.markdown"])
        expectEqual(b.notes.map(\.text), ["Alpha", "Plain notes", "Gamma"])
        expectEqual(b.insideVault, false)
        expectEqual(b.promptFromFolder, "Goal: outside.")
        expectEqual(b.folder, folder.standardizedFileURL.path, "stored as an absolute path")
        expectEqual(b.rootURL.standardizedFileURL.path, folder.standardizedFileURL.path)
        expectEqual(b.vaultSearchExclude, nil, "the whole vault is searched")
        expectEqual(b.notes.last?.fileURL.resolvingSymlinksInPath().path,
                    folder.appendingPathComponent("sub/c.markdown").resolvingSymlinksInPath().path)
        // No vault configured at all works the same way.
        expectEqual(try ContextStore.load(folder: folder, vaultRoot: nil, capBytes: 10_000).notes.count, 3)
        // The cap applies outside too.
        let capped = try ContextStore.load(folder: folder, vaultRoot: vault, capBytes: 7)
        expectEqual(capped.searched, true)
        expectEqual(capped.files.map(\.path), ["Client X/a.md", "Client X/notes.txt", "Client X/sub/c.markdown"])

        // Stored folder strings: vault-relative inside, absolute outside.
        let vp = vault.path
        let inside = vault.appendingPathComponent("Tech")
        expectEqual(ContextStore.storedFolder(inside, vaultPath: vp), "Tech")
        expectEqual(ContextStore.folderURL("Tech", vaultPath: vp)?.standardizedFileURL.path,
                    inside.standardizedFileURL.path)
        expectEqual(ContextStore.storedFolder(vault, vaultPath: vp), "")
        expectEqual(ContextStore.folderURL("", vaultPath: vp)?.standardizedFileURL.path, vault.standardizedFileURL.path)
        let abs = ContextStore.storedFolder(folder, vaultPath: vp)
        expectEqual(abs, folder.standardizedFileURL.path)
        expect(abs.hasPrefix("/"))
        expectEqual(ContextStore.folderURL(abs, vaultPath: vp)?.path, abs)
        expectEqual(ContextStore.storedFolder(folder, vaultPath: nil), abs)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        expectEqual(ContextStore.folderURL("~/Notes", vaultPath: vp)?.path, home + "/Notes")
        expectEqual(ContextStore.folderURL("~", vaultPath: vp)?.standardizedFileURL.path, home,
                    "bare ~ is the home directory, not a vault folder")
        expectEqual(ContextStore.folderURL("Tech", vaultPath: nil), nil, "relative needs a vault")
        // A sibling whose name starts with the vault's is outside.
        let sibling = URL(fileURLWithPath: vault.path + "-old/x")
        expectEqual(ContextStore.storedFolder(sibling, vaultPath: vp), sibling.path)
    }

    suite("ContextBundle search") {
        let rg = "/opt/homebrew/bin/rg"
        // Inside the vault: keys are vault-relative; the root _prompt.md is not a hit.
        let vault = try makeVault([
            "Projects/Acme/_prompt.md": "kafka goal",
            "Projects/Acme/a.md": "Kafka cluster has three brokers",
            "Projects/Acme/sub/b.md": "kafka only",
            "Projects/Acme/c.md": "nothing here",
            "Projects/Other/d.md": "kafka cluster elsewhere",
        ])
        defer { try? FileManager.default.removeItem(at: vault) }
        let inside = try ContextStore.load(folder: vault.appendingPathComponent("Projects/Acme"),
                                           vaultRoot: vault, capBytes: 10)
        expectEqual(inside.searched, true)
        let hits = inside.search(terms: ["kafka", "cluster"], rgBinary: rg)
        expectEqual(hits.map(\.path), ["Projects/Acme/a.md", "Projects/Acme/sub/b.md"],
                    "ranked, keyed by vault path, only the context folder, no _prompt.md")
        expect(hits.first?.text.contains("three brokers") == true)
        expectEqual(inside.search(terms: ["kafka"], rgBinary: rg, limit: 1).count, 1)

        // Best matches go whole while they fit the cap; the rest as excerpts.
        let long = "Kafka cluster sizing.\n" + String(repeating: "filler line\n", count: 300) + "kafka tail\n"
        let mixed = try makeVault(["Big/a.md": long, "Big/b.md": long + "cluster again\n", "Big/c.md": "kafka small"])
        defer { try? FileManager.default.removeItem(at: mixed) }
        let cap = long.utf8.count + 20   // room for one long note, then c.md
        let m = try ContextStore.load(folder: mixed.appendingPathComponent("Big"), vaultRoot: mixed, capBytes: cap)
        expectEqual(m.searched, true)
        let mh = m.search(terms: ["kafka", "cluster"], rgBinary: rg)
        expectEqual(mh.map(\.path), ["Big/b.md", "Big/a.md", "Big/c.md"])
        expect(mh[0].text.hasSuffix("cluster again\n"), "best match sent whole")
        expect(!mh[1].text.contains("kafka tail"), "no room left: an excerpt")
        expectEqual(mh[2].text, "kafka small")

        // Sent whole: no search.
        let whole = try ContextStore.load(folder: vault.appendingPathComponent("Projects/Acme"),
                                          vaultRoot: vault, capBytes: 10_000)
        expectEqual(whole.search(terms: ["kafka"], rgBinary: rg), [])

        // Outside: same files as load reads, even ones ignore files hide.
        let outer = try makeVault([
            "Client X/.ignore": "private/\n",
            "Client X/private/p.md": "kafka in an ignored folder",
            "Client X/UPPER.MD": "kafka shouting",
            "Client X/notes.txt": "kafka in text",
            "Client X/code.swift": "kafka in code",
            "Client X/node_modules/x.md": "kafka dependency",
            "Client X/sub/build/y.md": "kafka build output",
        ])
        defer { try? FileManager.default.removeItem(at: outer) }
        let out = try ContextStore.load(folder: outer.appendingPathComponent("Client X"), vaultRoot: vault, capBytes: 5)
        expectEqual(out.searched, true)
        expectEqual(out.files.map(\.path), ["Client X/UPPER.MD", "Client X/notes.txt", "Client X/private/p.md"])
        expectEqual(out.search(terms: ["kafka"], rgBinary: rg).map(\.path).sorted(),
                    ["Client X/UPPER.MD", "Client X/notes.txt", "Client X/private/p.md"])
    }

    suite("ContextStore symlinks") {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tpsym-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        func write(_ rel: String, _ text: String) throws {
            let url = base.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        func link(_ rel: String, to target: String) throws {
            let url = base.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: url, withDestinationURL: base.appendingPathComponent(target))
        }
        try write("vault/Tech/k.md", "vault note")
        try write("vault/Tech/_prompt.md", "Tech prompt")
        try write("ext/n.md", "outside note")
        try write("ext/_prompt.md", "Ext prompt")
        try write("elsewhere/real.md", "linked file")
        try link("techlink", to: "vault/Tech")
        try link("vault/Linked", to: "ext")
        try link("ext/sub/link.md", to: "elsewhere/real.md")
        let vault = base.appendingPathComponent("vault")

        // A symlink to a vault folder loads that folder's notes, keyed in the vault.
        let t = try ContextStore.load(folder: base.appendingPathComponent("techlink"), vaultRoot: vault, capBytes: 10_000)
        expectEqual(t.folder, "Tech")
        expectEqual(t.insideVault, true)
        expectEqual(t.notes.map(\.path), ["Tech/k.md"], "symlinked folder inside the vault")
        expectEqual(t.promptFromFolder, "Tech prompt")

        // A symlink in the vault to a folder outside it: outside rules, notes loaded.
        let linked = vault.appendingPathComponent("Linked")
        let o = try ContextStore.load(folder: linked, vaultRoot: vault, capBytes: 10_000)
        expectEqual(o.insideVault, false)
        expectEqual(o.notes.map(\.path), ["Linked/n.md", "Linked/sub/link.md"],
                    "symlinked folder outside the vault; a symlinked file keeps its own path")
        expectEqual(o.notes.map(\.text), ["outside note", "linked file"])
        expectEqual(o.promptFromFolder, "Ext prompt")

        // The real outside folder: a symlinked file is keyed by where it sits, not its target.
        let e = try ContextStore.load(folder: base.appendingPathComponent("ext"), vaultRoot: vault, capBytes: 10_000)
        expectEqual(e.notes.map(\.path), ["ext/n.md", "ext/sub/link.md"])
    }
}
