import Foundation

public enum SuggestionTrigger: Equatable, Sendable {
    case question(String)
    case manual

    public var label: String {
        switch self { case .question(let q): "Q: \(q)"; case .manual: "manual" }
    }
}

public struct SuggestionRequest: Equatable, Sendable {
    public var system: String
    public var input: String
    /// Note paths the model was shown; only these may become links.
    public var allowedNotes: Set<String>
    public init(system: String, input: String, allowedNotes: Set<String>) {
        self.system = system; self.input = input; self.allowedNotes = allowedNotes
    }
}

public enum PromptBuilder {
    public static let system = """
    You are a live assistant for the user during a call. The user is "You"; \
    everyone else is "Others". You get the user's goal for the conversation, \
    their notes, related notes from their knowledge base, and the latest part \
    of the conversation.

    Reply with ONLY one JSON object, no prose, no code fence:
    {"answers": [string], "questions": [string], "facts": [{"text": string, "note": string|null}]}

    - "answers": up to 3 things the user could say now in reply to what the \
    other side just asked. Concrete, grounded in the notes when possible.
    - "questions": up to 3 good follow-up questions the user could ask next, \
    serving the stated goal.
    - "facts": up to 3 short facts from the notes that matter right now; \
    "note" is the exact note path (as given after "## ") the fact came from, \
    or null.

    Each item is at most two short sentences, in English, ready to say aloud. \
    Use only what the notes and conversation support; if the notes don't cover \
    something, say so briefly in the answer rather than inventing details. \
    Ignore transcription noise and filler. Empty lists are fine.
    """

    public static func build(trigger: SuggestionTrigger, contextPrompt: String, context: ContextBundle,
                             snippets: [VaultSnippet], transcript: [Utterance],
                             windowSeconds: Double) -> SuggestionRequest {
        var parts: [String] = []
        let goal = contextPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append("# Conversation goal\n" + (goal.isEmpty ? "(none given)" : goal))
        if !context.notes.isEmpty {
            parts.append("# Context notes\n" + context.notes.map { "## \($0.path)\n\($0.text)" }.joined(separator: "\n\n"))
        }
        // A context note that search also found is shown once, in full.
        let contextPaths = Set(context.notes.map(\.path))
        let related = snippets.filter { !contextPaths.contains($0.path) }
        if !related.isEmpty {
            parts.append("# Related notes from the knowledge base\n"
                         + related.map { "## \($0.path)\n\($0.text)" }.joined(separator: "\n\n"))
        }
        parts.append("# Conversation (latest \(windowLabel(windowSeconds)))\n"
                     + transcriptText(transcript, windowSeconds: windowSeconds))
        switch trigger {
        case .question(let q): parts.append("# Now\nThe other side just asked: \"\(q)\"")
        case .manual: parts.append("# Now\nNo question was detected; the user asked for help with what is most useful at this point.")
        }
        let allowed = contextPaths.union(related.map(\.path))
        return SuggestionRequest(system: system, input: parts.joined(separator: "\n\n"), allowedNotes: allowed)
    }

    /// "5 min" for whole minutes, else exact seconds ("90 s").
    static func windowLabel(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return s >= 60 && s % 60 == 0 ? "\(s / 60) min" : "\(s) s"
    }

    /// Turns within `windowSeconds` of the latest utterance end, labelled.
    public static func transcriptText(_ utterances: [Utterance], windowSeconds: Double) -> String {
        guard let latest = utterances.map(\.end).max() else { return "(nothing yet)" }
        let from = latest - windowSeconds
        let lines = Timeline.turns(utterances.filter { $0.end >= from })
            .filter { $0.time >= from }
            .map { "\($0.track.label): \($0.text)" }
        return lines.isEmpty ? "(nothing yet)" : lines.joined(separator: "\n")
    }
}
