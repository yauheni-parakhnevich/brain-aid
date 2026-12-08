import Foundation
import TeleprompterCore

func wlkServiceTests() {
    suite("WLKService") {
        var c = TeleprompterConfig()
        c.wlkModel = "base.en"; c.wlkPort = 9001
        expectEqual(WLKService.arguments(c),
                    ["--backend", "mlx-whisper", "--model", "base.en", "--language", "en",
                     "--pcm-input", "--host", "127.0.0.1", "--port", "9001"])
        expectEqual((0..<7).map(WLKService.backoff), [2, 4, 8, 16, 30, 30, 30])
    }
}
