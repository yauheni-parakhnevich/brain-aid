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

extension Suggestion {
    /// Answers or questions, never both: a detected question gets answers
    /// only; a manual request keeps answers if there are any, else questions.
    public func oneKind(for trigger: SuggestionTrigger) -> Suggestion {
        var s = self
        switch trigger {
        case .question: s.questions = []
        case .manual: if !s.answers.isEmpty { s.questions = [] }
        }
        return s
    }
}

public enum SuggestionParser {
    public static func parse(_ output: String, allowedNotes: Set<String>) -> Suggestion {
        guard let obj = firstJSONObject(output) else {
            let raw = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return Suggestion(answers: raw.isEmpty ? [] : [String(raw.prefix(600))], questions: [], facts: [], raw: raw)
        }
        func trimmed(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        /// A string item, or an object's "text", else its first string value
        /// by key (models sometimes use {"answer": …}). Never `excluding`.
        func text(_ item: Any, excluding: Set<String> = []) -> String? {
            if let s = item as? String { return trimmed(s) }
            guard let d = item as? [String: Any] else { return nil }
            if let t = trimmed(d["text"] as? String) { return t }
            return d.keys.sorted().lazy
                .filter { $0 != "text" && !excluding.contains($0) }
                .compactMap { trimmed(d[$0] as? String) }.first
        }
        func items(_ key: String) -> [String] {
            Array((obj[key] as? [Any] ?? []).compactMap { text($0) }.prefix(3))
        }
        func link(_ note: String?) -> String? {
            guard let n = note?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return nil }
            if allowedNotes.contains(n) { return n }
            if allowedNotes.contains(n + ".md") { return n + ".md" }
            return nil
        }
        let facts = (obj["facts"] as? [Any] ?? []).compactMap { item -> Fact? in
            guard let t = text(item, excluding: ["note"]) else { return nil }
            return Fact(text: t, note: link((item as? [String: Any])?["note"] as? String))
        }
        return Suggestion(answers: items("answers"), questions: items("questions"), facts: Array(facts.prefix(3)))
    }

    private static let keys: Set<String> = ["answers", "questions", "facts"]

    /// The first balanced `{…}` (ignoring braces inside JSON strings) that
    /// parses as a JSON object with at least one suggestion key. Prose like
    /// "Sure {see below}:" is skipped, and so is a nested object (e.g. one
    /// fact) inside truncated output.
    static func firstJSONObject(_ s: String) -> [String: Any]? {
        let chars = Array(s)
        var from = 0
        while let start = chars[from...].firstIndex(of: "{") {
            if let end = balancedEnd(chars, from: start),
               let obj = try? JSONSerialization.jsonObject(with: Data(String(chars[start...end]).utf8)) as? [String: Any],
               !keys.isDisjoint(with: obj.keys) {
                return obj
            }
            from = start + 1
        }
        return nil
    }

    private static func balancedEnd(_ chars: [Character], from start: Int) -> Int? {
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
                if depth == 0 { return i }
            default: break
            }
        }
        return nil
    }
}
