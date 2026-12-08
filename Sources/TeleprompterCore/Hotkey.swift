/// A global hotkey in Carbon terms (virtual key code + modifier mask).
public struct HotkeySpec: Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }
}

public enum Hotkey {
    // Carbon modifier masks (cmdKey, shiftKey, optionKey, controlKey).
    static let mods: [String: UInt32] = ["cmd": 256, "command": 256, "shift": 512,
                                         "opt": 2048, "option": 2048, "alt": 2048,
                                         "ctrl": 4096, "control": 4096]
    // ANSI virtual key codes.
    static let keys: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
        "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29,
        "space": 49, "return": 36, "tab": 48,
    ]

    /// "ctrl+opt+space" → spec. Case-insensitive; requires at least one modifier.
    public static func parse(_ s: String) -> HotkeySpec? {
        let parts = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let keyName = parts.last, let key = keys[keyName] else { return nil }
        var mask: UInt32 = 0
        for m in parts.dropLast() {
            guard let v = mods[m] else { return nil }
            mask |= v
        }
        return HotkeySpec(keyCode: key, modifiers: mask)
    }
}
