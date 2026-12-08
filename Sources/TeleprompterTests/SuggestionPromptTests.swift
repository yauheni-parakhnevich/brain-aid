import Foundation
import TeleprompterCore

func suggestionPromptTests() {
    suite("PromptBuilder") {
        let ctx = ContextBundle(folder: "Projects/Acme",
                                notes: [ContextNote(path: "Projects/Acme/a.md", text: "Alpha facts")],
                                promptFromFolder: nil)
        let snippets = [VaultSnippet(path: "Tech/kafka.md", score: 2, text: "Kafka cluster: 3 brokers")]
        let utterances = [
            Utterance(track: .others, start: 10, end: 12, text: "Old remark."),
            Utterance(track: .you, start: 400, end: 401, text: "Hello."),
            Utterance(track: .others, start: 402, end: 404, text: "How big is the cluster?"),
        ]
        let r = PromptBuilder.build(trigger: .question("How big is the cluster?"),
                                    contextPrompt: "Agree test scope with the client.",
                                    context: ctx, snippets: snippets, transcript: utterances,
                                    windowSeconds: 300)
        expect(r.system.contains("\"answers\""), "system prompt states the JSON contract")
        expect(r.input.contains("Agree test scope with the client."))
        expect(r.input.contains("## Projects/Acme/a.md\nAlpha facts"))
        expect(r.input.contains("## Tech/kafka.md\nKafka cluster: 3 brokers"))
        expect(r.input.contains("You: Hello."))
        expect(r.input.contains("Others: How big is the cluster?"))
        expect(!r.input.contains("Old remark."), "outside the 300 s window ending at the latest line")
        expect(r.input.contains("The other side just asked: \"How big is the cluster?\""))
        expectEqual(r.allowedNotes, ["Projects/Acme/a.md", "Tech/kafka.md"])

        // A folder too large to send whole: listed, with matching excerpts.
        let big = ContextBundle(folder: "Projects/Big", notes: [],
                                files: ["a.md", "b.md", "c.md"].map {
                                    ContextFile(path: "Projects/Big/\($0)", relative: $0,
                                                fileURL: URL(fileURLWithPath: "/v/Projects/Big/\($0)"), bytes: 50_000)
                                }, searched: true, promptFromFolder: nil)
        let s = PromptBuilder.build(trigger: .manual, contextPrompt: "", context: big,
                                    contextSnippets: [VaultSnippet(path: "Projects/Big/b.md", score: 1, text: "B excerpt")],
                                    snippets: [VaultSnippet(path: "Projects/Big/c.md", score: 1, text: "dup"),
                                               VaultSnippet(path: "Tech/kafka.md", score: 1, text: "Kafka")],
                                    transcript: [], windowSeconds: 300)
        expect(s.input.contains("too large to include whole"))
        expect(s.input.contains("- Projects/Big/a.md\n- Projects/Big/b.md\n- Projects/Big/c.md"), "every note listed")
        expect(s.input.contains("## Projects/Big/b.md\nB excerpt"))
        expect(!s.input.contains("dup"), "vault hits inside the context folder are dropped")
        expectEqual(s.allowedNotes, ["Projects/Big/b.md", "Tech/kafka.md"], "only notes whose text was shown")

        let manual = PromptBuilder.build(trigger: .manual, contextPrompt: "", context: .empty,
                                         snippets: [], transcript: [], windowSeconds: 300)
        expect(manual.input.contains("No question was detected"), "manual trigger wording")
        expect(manual.input.contains("never both"), "manual asks for answers or questions, not both")
        let asked = PromptBuilder.build(trigger: .question("What is the budget?"), contextPrompt: "", context: .empty,
                                        snippets: [], transcript: [], windowSeconds: 60)
        expect(asked.input.contains("leave \"questions\" empty"), "a question asks for answers only")
        let both = Suggestion(answers: ["A"], questions: ["Q"], facts: [Fact(text: "F", note: nil)])
        expectEqual(both.oneKind(for: .question("x")), Suggestion(answers: ["A"], questions: [], facts: both.facts),
                    "a question keeps answers only")
        expectEqual(both.oneKind(for: .manual).questions, [], "manual with answers drops questions")
        let onlyQ = Suggestion(answers: [], questions: ["Q"], facts: [])
        expectEqual(onlyQ.oneKind(for: .manual), onlyQ, "manual keeps questions when there are no answers")
        expectEqual(onlyQ.oneKind(for: .question("x")).questions, [], "a question never shows questions")
        expect(r.input.contains("# Conversation (latest 5 min)\n"), "300 s window label")

        // The window label never truncates to a wrong number of minutes.
        func label(_ w: Double) -> String {
            let i = PromptBuilder.build(trigger: .manual, contextPrompt: "", context: .empty, snippets: [],
                                        transcript: [], windowSeconds: w).input
            return i.components(separatedBy: "\n").first { $0.hasPrefix("# Conversation (") } ?? ""
        }
        expectEqual(label(90), "# Conversation (latest 90 s)")
        expectEqual(label(30), "# Conversation (latest 30 s)")
        expectEqual(label(120), "# Conversation (latest 2 min)")

        // A note both in the context and among the search hits appears once,
        // as the context copy; an emptied snippet list drops its header.
        let dup = PromptBuilder.build(trigger: .manual, contextPrompt: "", context: ctx,
                                      snippets: [VaultSnippet(path: "Projects/Acme/a.md", score: 3, text: "Alpha snippet"),
                                                 VaultSnippet(path: "Tech/kafka.md", score: 2, text: "Kafka snip")],
                                      transcript: [], windowSeconds: 300)
        expectEqual(dup.input.components(separatedBy: "## Projects/Acme/a.md").count - 1, 1, "deduped")
        expect(dup.input.contains("## Projects/Acme/a.md\nAlpha facts"), "context copy kept")
        expect(!dup.input.contains("Alpha snippet"))
        expect(dup.input.contains("## Tech/kafka.md\nKafka snip"))
        expectEqual(dup.allowedNotes, ["Projects/Acme/a.md", "Tech/kafka.md"])
        let onlyDup = PromptBuilder.build(trigger: .manual, contextPrompt: "", context: ctx,
                                          snippets: [VaultSnippet(path: "Projects/Acme/a.md", score: 3, text: "x")],
                                          transcript: [], windowSeconds: 300)
        expect(!onlyDup.input.contains("# Related notes"), "no empty snippets section")
    }

    suite("SuggestionParser") {
        let allowed: Set<String> = ["Tech/kafka.md"]
        // Spike shape: items as {"text": …}, wrapped in prose and a code fence.
        let out = """
        Here you go:
        ```json
        {"answers":[{"text":"Three brokers {per AZ}."}],"questions":["Who owns the upgrade?"],
         "facts":[{"text":"Cluster runs Kafka 3.6","note":"Tech/kafka"},{"text":"Invented","note":"Made/up.md"}]}
        ```
        """
        let s = SuggestionParser.parse(out, allowedNotes: allowed)
        expectEqual(s.answers, ["Three brokers {per AZ}."], "braces inside strings don't break extraction")
        expectEqual(s.questions, ["Who owns the upgrade?"])
        expectEqual(s.facts, [Fact(text: "Cluster runs Kafka 3.6", note: "Tech/kafka.md"),
                              Fact(text: "Invented", note: nil)], "unknown note → no link; missing .md tolerated")
        expectEqual(s.raw, nil)

        let four = #"{"answers":["a","b","c","d"],"questions":[],"facts":[]}"#
        expectEqual(SuggestionParser.parse(four, allowedNotes: []).answers.count, 3, "max three")

        let garbage = SuggestionParser.parse("I could not find anything useful.", allowedNotes: [])
        expectEqual(garbage.answers, ["I could not find anything useful."], "raw text shown in Answers")
        expectEqual(garbage.raw, "I could not find anything useful.")

        // A brace in the prose before the JSON doesn't hide the JSON.
        let prose = SuggestionParser.parse("Sure {see below}:\n{\"answers\":[\"A\"],\"questions\":[],\"facts\":[]}",
                                           allowedNotes: [])
        expectEqual(prose.raw, nil, "JSON found after a non-JSON {…}")
        expectEqual(prose.answers, ["A"])
        let unbalanced = SuggestionParser.parse("Note { unclosed\n{\"answers\":[\"B\"]}", allowedNotes: [])
        expectEqual(unbalanced.answers, ["B"], "an unbalanced { is skipped")
        let truncated = #"{"answers":["A"],"facts":[{"text":"x","note":null}"#
        let cut = SuggestionParser.parse(truncated, allowedNotes: [])
        expectEqual(cut.raw, truncated, "truncated JSON: an inner object is not taken as the suggestion")
        expectEqual(cut.answers, [truncated])

        // Items as objects under another key; empty items dropped everywhere.
        let shapes = SuggestionParser.parse(#"""
        {"answers":[{"answer":"A1"},{"text":" "},{"z":"Z","b":"B"}],
         "questions":[{"question":"Q1"},""],
         "facts":[{"text":"  ","note":null},{"fact":"F1","note":"Tech/kafka.md"},"  ",
                  {"note":"Tech/kafka.md"},{"text":" F2 "}]}
        """#, allowedNotes: allowed)
        expectEqual(shapes.answers, ["A1", "B"], "\"text\", else the first string value by key")
        expectEqual(shapes.questions, ["Q1"])
        expectEqual(shapes.facts, [Fact(text: "F1", note: "Tech/kafka.md"), Fact(text: "F2", note: nil)],
                    "empty facts dropped; note is never the text")
    }
}
