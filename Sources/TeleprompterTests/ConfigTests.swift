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
}
