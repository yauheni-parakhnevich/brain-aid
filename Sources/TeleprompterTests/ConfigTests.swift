import Foundation
import TeleprompterCore

func configTests() {
    suite("Config") {
        let d = TeleprompterConfig()
        expectEqual(d.wlkModel, "small.en")
        expectEqual(d.wlkBackend, "mlx-whisper")
        expectEqual(d.wlkPort, 8765)

        // Missing keys fall back to defaults; present keys win.
        let partial = Data(#"{"wlkPort": 9000}"#.utf8)
        let c = try JSONDecoder().decode(TeleprompterConfig.self, from: partial)
        expectEqual(c.wlkPort, 9000)
        expectEqual(c.wlkModel, "small.en")

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        expectEqual(TeleprompterConfig.expand("~/x"), home + "/x")
        expectEqual(TeleprompterConfig.expand("/abs"), "/abs")
        expectEqual(TeleprompterConfig.expand("~"), home)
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
    }

    suite("Config file") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tpconfig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")

        // Missing file: defaults, no error; saving creates it.
        let (missing, missingErr) = TeleprompterConfig.loadReporting(from: url)
        expectEqual(missing, TeleprompterConfig())
        expect(missingErr == nil)
        var m = missing
        m.wlkPort = 9100
        expect(m.save(to: url) == nil)
        expectEqual(TeleprompterConfig.loadReporting(from: url).0.wlkPort, 9100)

        // One bad key falls back alone; the rest is kept.
        try Data(#"{"wlkPort": "oops", "wlkModel": "medium.en", "recentContexts": 5, "hotkey": "cmd+k"}"#.utf8)
            .write(to: url)
        let (bad, badErr) = TeleprompterConfig.loadReporting(from: url)
        expect(badErr == nil, "a wrongly typed key is not a file error")
        expectEqual(bad.wlkPort, 8765)
        expectEqual(bad.wlkModel, "medium.en")
        expectEqual(bad.hotkey, "cmd+k")
        expectEqual(bad.recentContexts, [])

        // One bad recent context is dropped alone; the others are kept.
        try Data(#"{"recentContexts": [{"folder": "A", "prompt": "p"}, 5, {"folder": "B"}, {"folder": "C", "prompt": "q"}]}"#.utf8)
            .write(to: url)
        let (rc, rcErr) = TeleprompterConfig.loadReporting(from: url)
        expect(rcErr == nil)
        expectEqual(rc.recentContexts, [RecentContext(folder: "A", prompt: "p"), RecentContext(folder: "C", prompt: "q")])

        // An empty or whitespace-only file is treated like a missing one.
        for blank in ["", "  \n\t\n"] {
            try Data(blank.utf8).write(to: url)
            let (e, eErr) = TeleprompterConfig.loadReporting(from: url)
            expectEqual(e, TeleprompterConfig())
            expect(eErr == nil, "blank file \(blank.debugDescription) is not an error")
            var s = e
            s.wlkPort = 9200
            expect(s.save(to: url) == nil, "save replaces a blank file")
            expectEqual(TeleprompterConfig.loadReporting(from: url).0.wlkPort, 9200)
        }

        // A file that does not parse is reported and never overwritten.
        let broken = Data(#"{"wlkPort": 9000,,}"#.utf8)
        try broken.write(to: url)
        let (dflt, err) = TeleprompterConfig.loadReporting(from: url)
        expect(err != nil, "parse failure reported")
        expectEqual(dflt, TeleprompterConfig())
        expect(dflt.save(to: url) != nil, "save refuses to replace an unparseable file")
        expectEqual(try Data(contentsOf: url), broken)
        try Data("[1, 2]".utf8).write(to: url)
        expect(TeleprompterConfig.loadReporting(from: url).1 != nil, "not an object")
        expect(TeleprompterConfig().save(to: url) != nil)

        // Unknown keys survive a save; a key cleared to nil is removed.
        try Data(#"{"futureKey": {"a": 1}, "vaultPath": "/old", "wlkPort": 9000}"#.utf8).write(to: url)
        var k = TeleprompterConfig.loadReporting(from: url).0
        expectEqual(k.vaultPath, "/old")
        k.vaultPath = nil
        k.hotkey = "cmd+j"
        expect(k.save(to: url) == nil)
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        expectEqual((obj?["futureKey"] as? [String: Any])?["a"] as? Int, 1, "unknown key kept")
        expect(obj?["vaultPath"] == nil, "cleared key removed")
        expectEqual(obj?["wlkPort"] as? Int, 9000)
        expectEqual(TeleprompterConfig.loadReporting(from: url).0, k)
    }
}
