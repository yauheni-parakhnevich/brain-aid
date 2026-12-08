import Foundation
import TeleprompterCore

/// TELEPROMPTER_SUGGEST_INTEGRATION=1 swift run TeleprompterTests
/// One real `claude -p` call on made-up fixtures (no vault content).
func suggestionIntegrationTests() async {
    guard ProcessInfo.processInfo.environment["TELEPROMPTER_SUGGEST_INTEGRATION"] == "1" else { return }
    await asyncSuite("Suggestion integration (real claude -p)") {
        let ctx = ContextBundle(folder: "Projects/Acme", notes: [
            ContextNote(path: "Projects/Acme/scope.md",
                        text: "Acme test engagement. In scope: payments API, mobile app login. Out of scope: legacy admin portal. Kickoff 12 Jan."),
            ContextNote(path: "Projects/Acme/team.md",
                        text: "Acme side: Dana (QA lead), Omar (platform). Our side: 2 test engineers from February. Environments: staging only, VPN required."),
        ], truncated: false, promptFromFolder: nil)
        let snippets = [VaultSnippet(path: "Tech/perf-testing.md", score: 2,
                                     text: "Performance tests need a dedicated environment; staging is shared and gives noisy results.")]
        let lines: [(LiveTrack, String)] = [
            (.others, "Thanks for joining. We want to agree the test scope today."),
            (.you, "Sure, we prepared a draft based on the kickoff notes."),
            (.others, "Good. The payments API is the priority for us."),
            (.you, "Agreed, and the mobile login flow as well."),
            (.others, "What about the admin portal, is that included?"),
            (.others, "And can you also run performance tests on staging?"),
        ]
        let utterances = lines.enumerated().map { i, l in
            Utterance(track: l.0, start: Double(i * 5), end: Double(i * 5 + 4), text: l.1)
        }
        let req = PromptBuilder.build(trigger: .question("And can you also run performance tests on staging?"),
                                      contextPrompt: "Agree test scope and environments with Acme.",
                                      context: ctx, snippets: snippets, transcript: utterances, windowSeconds: 300)
        let t0 = Date()
        let out = try await ClaudeRunner(binary: "~/.local/bin/claude", model: "sonnet", timeout: 60).run(req)
        let dt = Date().timeIntervalSince(t0)
        let s = SuggestionParser.parse(out, allowedNotes: req.allowedNotes)
        print(String(format: "suggest-integration: %.1f s, %d bytes in, %d bytes out", dt, req.input.utf8.count, out.utf8.count))
        print("suggest-integration: starts with: \(out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))")
        s.answers.forEach { print("  A: \($0)") }
        s.questions.forEach { print("  Q: \($0)") }
        s.facts.forEach { print("  F: \($0.text) [\($0.note ?? "-")]") }
        expectEqual(s.raw, nil, "output parsed as JSON")
        expect(!s.answers.isEmpty, "has answers")
        expect(s.facts.allSatisfy { $0.note == nil || req.allowedNotes.contains($0.note!) }, "fact links only to given notes")
    }
}
