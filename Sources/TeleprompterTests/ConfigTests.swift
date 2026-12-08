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
    }
}
