import Foundation
import BrainAidCore

func configTests() {
    suite("Config") {
        let d = BrainAidConfig()
        expectEqual(d.wlkModel, "small.en")
        expectEqual(d.wlkBackend, "mlx-whisper")
        expectEqual(d.wlkPort, 8765)

        // Missing keys fall back to defaults; present keys win.
        let partial = Data(#"{"wlkPort": 9000}"#.utf8)
        let c = try JSONDecoder().decode(BrainAidConfig.self, from: partial)
        expectEqual(c.wlkPort, 9000)
        expectEqual(c.wlkModel, "small.en")

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        expectEqual(BrainAidConfig.expand("~/x"), home + "/x")
        expectEqual(BrainAidConfig.expand("/abs"), "/abs")
        expectEqual(BrainAidConfig.expand("~"), home)
        expect(d.audioSocketPath.hasSuffix("/Library/Application Support/hearingaid/audio.sock"))
        expect(d.controlSocketPath.hasSuffix("/hearingaid/hearingaidd.sock"))

        // Stage 3 keys.
        expectEqual(d.vaultPath, nil)
        expectEqual(d.claudeBinary, "~/.local/bin/claude")
        expectEqual(d.rgBinary, "/opt/homebrew/bin/rg")
        expectEqual(d.suggestionModel, "sonnet")
        expectEqual(d.contextCapBytes, 60_000)
        expectEqual(d.transcriptWindowSeconds, 300)
        expectEqual(d.hotkey, "ctrl+opt+space")
        expectEqual(d.recentContexts, [])

        var r = BrainAidConfig()
        r.vaultPath = "/v"
        r.remember(RecentContext(folder: "Projects/A", prompt: "p1"))
        r.remember(RecentContext(folder: "Projects/B", prompt: "p2"))
        r.remember(RecentContext(folder: "Projects/A", prompt: "p3"))   // moves to front, replaces prompt
        expectEqual(r.recentContexts.map(\.folder), ["Projects/A", "Projects/B"])
        expectEqual(r.recentContexts.first?.prompt, "p3")
        for i in 0..<10 { r.remember(RecentContext(folder: "F\(i)", prompt: "")) }
        expectEqual(r.recentContexts.count, 5, "keeps five")
        // Sources default to both on; old entries without the keys still decode.
        let old = try JSONDecoder().decode(RecentContext.self, from: Data(#"{"folder":"A","prompt":"p"}"#.utf8))
        expect(old.useFolder && old.useVault, "missing source keys mean on")
        let folderOnly = RecentContext(folder: "A", prompt: "p", useFolder: true, useVault: false)
        expectEqual(try JSONDecoder().decode(RecentContext.self, from: JSONEncoder().encode(folderOnly)), folderOnly)
        let partialKeys = try JSONDecoder().decode(RecentContext.self, from: Data(#"{"folder":"A","prompt":"p","useVault":false}"#.utf8))
        expect(partialKeys.useFolder && !partialKeys.useVault, "each source key on its own")

        var f = BrainAidConfig()
        f.recentContexts = [RecentContext(folder: "A", prompt: "1"), RecentContext(folder: "B", prompt: ""),
                            RecentContext(folder: "A", prompt: "2")]   // a hand-edited file may repeat one
        f.forget(folder: "A")
        expectEqual(f.recentContexts.map(\.folder), ["B"], "forget drops every entry for the folder")
        f.forget(folder: "missing")
        expectEqual(f.recentContexts.map(\.folder), ["B"], "forgetting an unknown folder changes nothing")

        // Round trip through JSON keeps every key.
        let rt = try JSONDecoder().decode(BrainAidConfig.self, from: JSONEncoder().encode(r))
        expectEqual(rt, r)
    }

    suite("Config legacy folder") {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tplegacy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("teleprompter"), new = root.appendingPathComponent("brain-aid")
        try? FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try? Data("{}".utf8).write(to: old.appendingPathComponent("config.json"))
        expect(BrainAidConfig.moveLegacy(from: old, to: new), "old folder moved")
        expect(FileManager.default.fileExists(atPath: new.appendingPathComponent("config.json").path), "config kept")
        expect(!FileManager.default.fileExists(atPath: old.path), "old folder gone")
        try? FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        expect(!BrainAidConfig.moveLegacy(from: old, to: new), "an existing new folder is never replaced")
        expect(!BrainAidConfig.moveLegacy(from: root.appendingPathComponent("none"), to: root.appendingPathComponent("x")),
               "nothing to move")
    }
    suite("Config file") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tpconfig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")

        // Missing file: defaults, no error; saving creates it.
        let (missing, missingErr) = BrainAidConfig.loadReporting(from: url)
        expectEqual(missing, BrainAidConfig())
        expect(missingErr == nil)
        var m = missing
        m.wlkPort = 9100
        expect(m.save(to: url) == nil)
        expectEqual(BrainAidConfig.loadReporting(from: url).0.wlkPort, 9100)

        // One bad key falls back alone; the rest is kept.
        try Data(#"{"wlkPort": "oops", "wlkModel": "medium.en", "recentContexts": 5, "hotkey": "cmd+k"}"#.utf8)
            .write(to: url)
        let (bad, badErr) = BrainAidConfig.loadReporting(from: url)
        expect(badErr == nil, "a wrongly typed key is not a file error")
        expectEqual(bad.wlkPort, 8765)
        expectEqual(bad.wlkModel, "medium.en")
        expectEqual(bad.hotkey, "cmd+k")
        expectEqual(bad.recentContexts, [])

        // One bad recent context is dropped alone; the others are kept.
        try Data(#"{"recentContexts": [{"folder": "A", "prompt": "p"}, 5, {"folder": "B"}, {"folder": "C", "prompt": "q"}]}"#.utf8)
            .write(to: url)
        let (rc, rcErr) = BrainAidConfig.loadReporting(from: url)
        expect(rcErr == nil)
        expectEqual(rc.recentContexts, [RecentContext(folder: "A", prompt: "p"), RecentContext(folder: "C", prompt: "q")])

        // An empty or whitespace-only file is treated like a missing one.
        for blank in ["", "  \n\t\n"] {
            try Data(blank.utf8).write(to: url)
            let (e, eErr) = BrainAidConfig.loadReporting(from: url)
            expectEqual(e, BrainAidConfig())
            expect(eErr == nil, "blank file \(blank.debugDescription) is not an error")
            var s = e
            s.wlkPort = 9200
            expect(s.save(to: url) == nil, "save replaces a blank file")
            expectEqual(BrainAidConfig.loadReporting(from: url).0.wlkPort, 9200)
        }

        // A file that does not parse is reported and never overwritten.
        let broken = Data(#"{"wlkPort": 9000,,}"#.utf8)
        try broken.write(to: url)
        let (dflt, err) = BrainAidConfig.loadReporting(from: url)
        expect(err != nil, "parse failure reported")
        expectEqual(dflt, BrainAidConfig())
        expect(dflt.save(to: url) != nil, "save refuses to replace an unparseable file")
        expectEqual(try Data(contentsOf: url), broken)
        try Data("[1, 2]".utf8).write(to: url)
        expect(BrainAidConfig.loadReporting(from: url).1 != nil, "not an object")
        expect(BrainAidConfig().save(to: url) != nil)

        // Unknown keys survive a save; a key cleared to nil is removed.
        try Data(#"{"futureKey": {"a": 1}, "vaultPath": "/old", "wlkPort": 9000}"#.utf8).write(to: url)
        var k = BrainAidConfig.loadReporting(from: url).0
        expectEqual(k.vaultPath, "/old")
        k.vaultPath = nil
        k.hotkey = "cmd+j"
        expect(k.save(to: url) == nil)
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        expectEqual((obj?["futureKey"] as? [String: Any])?["a"] as? Int, 1, "unknown key kept")
        expect(obj?["vaultPath"] == nil, "cleared key removed")
        expectEqual(obj?["wlkPort"] as? Int, 9000)
        expectEqual(BrainAidConfig.loadReporting(from: url).0, k)
    }
}
