import Foundation

/// Appends each suggestion set to `<recording folder>/suggestions.md`.
public enum SuggestionLog {
    public static let fileName = "suggestions.md"

    public static func entry(trigger: SuggestionTrigger, suggestion: Suggestion, at: Date, elapsed: Double) -> String {
        let s = max(0, Int(elapsed))
        var out = String(format: "## [%02d:%02d:%02d] ", s / 3600, s / 60 % 60, s % 60) + trigger.label + "\n\n"
        func section(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            out += "**\(title)**\n" + items.map { "- \($0)\n" }.joined() + "\n"
        }
        section("Answers", suggestion.answers)
        section("Ask", suggestion.questions)
        section("Facts", suggestion.facts.map { f in
            guard let n = f.note else { return f.text }
            return "\(f.text) ([[\(n.hasSuffix(".md") ? String(n.dropLast(3)) : n)]])"
        })
        return out
    }

    /// Best effort: a failure to log never affects the UI.
    public static func append(_ entry: String, folder: String) {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(fileName)
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? "# Suggestions\n\n".write(to: url, atomically: true, encoding: .utf8)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(entry.utf8))
    }
}
