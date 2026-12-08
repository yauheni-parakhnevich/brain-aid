import Foundation

/// Appends each suggestion set to `<recording folder>/suggestions.md`.
public enum SuggestionLog {
    public static let fileName = "suggestions.md"
    static let header = "# Suggestions\n\n"

    public static func entry(trigger: SuggestionTrigger, suggestion: Suggestion, elapsed: Double) -> String {
        let s = max(0, Int(elapsed))
        var out = String(format: "## [%02d:%02d:%02d] ", s / 3600, s / 60 % 60, s % 60) + oneLine(trigger.label) + "\n\n"
        func section(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            out += "**\(title)**\n" + items.map { "- \(oneLine($0))\n" }.joined() + "\n"
        }
        section("Answers", suggestion.answers)
        section("Ask", suggestion.questions)
        section("Facts", suggestion.facts.map { f in
            guard let n = f.note else { return f.text }
            return "\(f.text) ([[\(n.hasSuffix(".md") ? String(n.dropLast(3)) : n)]])"
        })
        return out
    }

    /// Newlines inside an item would break the Markdown list.
    private static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// Best effort: a failure to log never affects the UI. Safe against
    /// concurrent appenders: the file appears with its header atomically,
    /// and each entry is a single O_APPEND write.
    public static func append(_ entry: String, folder: String) {
        let path = URL(fileURLWithPath: folder).appendingPathComponent(fileName).path
        createWithHeader(path, in: folder)
        let fd = open(path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = UnixSocket.writeAll(fd, Data(entry.utf8))
    }

    /// Writes the header to a temp file and links it into place; link()
    /// fails with EEXIST if the log already exists, leaving it untouched.
    /// On a volume without hard links, falls back to O_CREAT|O_EXCL (only
    /// one creator wins; an appender may then land just before the header).
    private static func createWithHeader(_ path: String, in folder: String) {
        guard access(path, F_OK) != 0 else { return }
        let tmp = URL(fileURLWithPath: folder).appendingPathComponent(".\(fileName).\(UUID().uuidString)").path
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return }
        let ok = UnixSocket.writeAll(fd, Data(header.utf8))
        close(fd)
        let linked = ok && link(tmp, path) == 0
        let linkErr = errno
        unlink(tmp)
        guard ok, !linked, linkErr != EEXIST else { return }
        let direct = open(path, O_WRONLY | O_CREAT | O_EXCL | O_APPEND | O_CLOEXEC, 0o644)
        guard direct >= 0 else { return }
        _ = UnixSocket.writeAll(direct, Data(header.utf8))
        close(direct)
    }
}
