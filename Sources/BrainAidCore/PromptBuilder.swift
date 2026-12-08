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
    /// The conversation section of `input`, for the journal.
    public var transcript: String
    public init(system: String, input: String, allowedNotes: Set<String>, transcript: String = "") {
        self.system = system; self.input = input; self.allowedNotes = allowedNotes; self.transcript = transcript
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
    Fill "answers" or "questions", never both; the "# Now" section says which.
    - "facts": up to 3 short facts from the notes that matter right now; \
    "note" is the exact note path (as given after "## ") the fact came from, \
    or null.

    Each item is at most two short sentences, in English, ready to say aloud. \
    Use only what the notes and conversation support; if the notes don't cover \
    something, say so briefly in the answer rather than inventing details. \
    Ignore transcription noise and filler. Empty lists are fine.
    """

    /// Most note paths listed for a context folder too large to send whole.
    static let maxListedNotes = 300

    /// `contextSnippets`: matches from a `searched` context folder.
    public static func build(trigger: SuggestionTrigger, contextPrompt: String, context: ContextBundle,
                             contextSnippets: [VaultSnippet] = [], snippets: [VaultSnippet],
                             transcript: [Utterance], windowSeconds: Double) -> SuggestionRequest {
        var parts: [String] = []
        let goal = contextPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append("# Conversation goal\n" + (goal.isEmpty ? "(none given)" : goal))
        if !context.notes.isEmpty {
            parts.append("# Context notes\n" + context.notes.map { "## \($0.path)\n\($0.text)" }.joined(separator: "\n\n"))
        }
        if context.searched {
            let listed = context.files.prefix(maxListedNotes).map { "- \($0.path)" }
            let more = context.files.count > maxListedNotes ? "\n- … and \(context.files.count - maxListedNotes) more" : ""
            var section = "# Context notes\nThe user's context folder is too large to include whole. Its notes:\n"
                + listed.joined(separator: "\n") + more
            if !contextSnippets.isEmpty {
                section += "\n\nThe notes that best match the conversation, whole or as an excerpt:\n\n"
                    + contextSnippets.map { "## \($0.path)\n\($0.text)" }.joined(separator: "\n\n")
            }
            parts.append(section)
        }
        // A context note that search also found is shown once, as context.
        let contextPaths = Set(context.files.map(\.path))
        let related = snippets.filter { !contextPaths.contains($0.path) }
        if !related.isEmpty {
            parts.append("# Related notes from the knowledge base\n"
                         + related.map { "## \($0.path)\n\($0.text)" }.joined(separator: "\n\n"))
        }
        let conversation = transcriptText(transcript, windowSeconds: windowSeconds)
        parts.append("# Conversation (latest \(windowLabel(windowSeconds)))\n" + conversation)
        switch trigger {
        case .question(let q):
            parts.append("# Now\nThe other side just asked: \"\(q)\"\nGive answers to it, and leave \"questions\" empty.")
        case .manual:
            parts.append("# Now\nNo question was detected; the user asked for help with what is most useful at this point. "
                         + "If the other side's latest turn is waiting for a reply, give answers; otherwise give questions "
                         + "the user could ask next: never both.")
        }
        // Only notes whose text the model saw can become links.
        let allowed = Set(context.notes.map(\.path)).union(contextSnippets.map(\.path)).union(related.map(\.path))
        return SuggestionRequest(system: system, input: parts.joined(separator: "\n\n"), allowedNotes: allowed,
                                 transcript: conversation)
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
