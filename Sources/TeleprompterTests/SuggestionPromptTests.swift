import Foundation
import TeleprompterCore

func suggestionPromptTests() {
    suite("PromptBuilder") {
        let ctx = ContextBundle(folder: "Projects/Acme",
                                notes: [ContextNote(path: "Projects/Acme/a.md", text: "Alpha facts")],
                                truncated: false, promptFromFolder: nil)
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

        let manual = PromptBuilder.build(trigger: .manual, contextPrompt: "", context: .empty,
                                         snippets: [], transcript: [], windowSeconds: 300)
        expect(manual.input.contains("No question was detected"), "manual trigger wording")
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
    }
}
