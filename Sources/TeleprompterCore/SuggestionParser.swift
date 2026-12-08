import Foundation

public struct Fact: Equatable, Sendable {
    public var text: String
    public var note: String?
    public init(text: String, note: String?) { self.text = text; self.note = note }
}

public struct Suggestion: Equatable, Sendable {
    public var answers: [String]
    public var questions: [String]
    public var facts: [Fact]
    /// Set when the output wasn't JSON; the text is then shown as one answer.
    public var raw: String?
    public init(answers: [String], questions: [String], facts: [Fact], raw: String? = nil) {
        self.answers = answers; self.questions = questions; self.facts = facts; self.raw = raw
    }
}

public enum SuggestionParser {
    public static func parse(_ output: String, allowedNotes: Set<String>) -> Suggestion {
        guard let json = firstJSONObject(output),
              let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            let raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return Suggestion(answers: raw.isEmpty ? [] : [String(raw.prefix(600))], questions: [], facts: [], raw: raw)
        }
        func items(_ key: String) -> [String] {
            (obj[key] as? [Any] ?? []).compactMap { item -> String? in
                if let s = item as? String { return s }
                return (item as? [String: Any])?["text"] as? String
            }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(3).map { $0 }
        }
        func link(_ note: String?) -> String? {
            guard let n = note?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return nil }
            if allowedNotes.contains(n) { return n }
            if allowedNotes.contains(n + ".md") { return n + ".md" }
            return nil
        }
        let facts = (obj["facts"] as? [Any] ?? []).compactMap { item -> Fact? in
            if let s = item as? String { return Fact(text: s, note: nil) }
            guard let d = item as? [String: Any], let t = d["text"] as? String else { return nil }
            return Fact(text: t, note: link(d["note"] as? String))
        }
        return Suggestion(answers: items("answers"), questions: items("questions"), facts: Array(facts.prefix(3)))
    }

    /// The first balanced `{…}`, ignoring braces inside JSON strings.
    static func firstJSONObject(_ s: String) -> String? {
        let chars = Array(s)
        guard let start = chars.firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        for i in start..<chars.count {
            let c = chars[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"": inString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return String(chars[start...i]) }
            default: break
            }
        }
        return nil
    }
}
