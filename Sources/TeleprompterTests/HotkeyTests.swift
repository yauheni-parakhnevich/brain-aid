import TeleprompterCore

func hotkeyTests() {
    suite("Hotkey") {
        expectEqual(Hotkey.parse("ctrl+opt+space"), HotkeySpec(keyCode: 49, modifiers: 4096 | 2048))
        expectEqual(Hotkey.parse("Cmd+Shift+T"), HotkeySpec(keyCode: 17, modifiers: 256 | 512))
        expectEqual(Hotkey.parse(" ctrl + opt + space "), HotkeySpec(keyCode: 49, modifiers: 4096 | 2048), "spaces around parts")
        expectEqual(Hotkey.parse("space"), nil, "needs a modifier")
        expectEqual(Hotkey.parse("ctrl+opt+banana"), nil)
        expectEqual(Hotkey.parse("ctrl+hyper+space"), nil, "unknown modifier")
        expectEqual(Hotkey.parse("ctrl+opt"), nil, "a modifier is not a key")
        expectEqual(Hotkey.parse(""), nil)
    }
}
