import Foundation
import TeleprompterCore

func suggestionPanelTests() {
    suite("SuggestionPanel") {
        let a = Suggestion(answers: ["a"], questions: [], facts: [])
        let b = Suggestion(answers: ["b"], questions: [], facts: [])
        let t0 = Date(timeIntervalSince1970: 100), t1 = Date(timeIntervalSince1970: 200)
        var p = SuggestionPanel()
        expect(p.shown == nil && p.running == nil && p.failure == nil, "starts empty")

        p.apply(.running(.manual))
        expectEqual(p.running, .manual)
        expect(p.shown == nil, "nothing to show yet")

        p.apply(.ready(a, .manual, t0, firedAt: t0))
        expectEqual(p.shown?.suggestion, a)
        expectEqual(p.shown?.at, t0)
        expect(p.running == nil, "not running once ready")

        p.apply(.running(.question("why?")))
        expectEqual(p.running, .question("why?"))
        expectEqual(p.shown?.suggestion, a, "previous suggestion kept while the next runs")
        expectEqual(p.shown?.trigger, .manual)

        p.apply(.failed("claude took too long"))
        expectEqual(p.failure, "claude took too long")
        expectEqual(p.shown?.suggestion, a, "kept after a failure")

        p.apply(.running(.manual))
        expect(p.failure == nil, "failure cleared by a new call")
        p.apply(.ready(b, .manual, t1, firedAt: t0))
        expectEqual(p.shown?.suggestion, b, "newer on top")
        expectEqual(p.shown?.at, t1)
        expectEqual(p.shown?.firedAt, t0)
        expectEqual(p.entries.map(\.suggestion), [b, a], "older kept below")
        expect(p.entries[0].id != p.entries[1].id, "entries have distinct ids")
        let topID = p.entries[0].id
        p.apply(.ready(a, .manual, t1, firedAt: t1))
        expectEqual(p.entries[1].id, topID, "an entry keeps its id when pushed down")

        var capped = SuggestionPanel()
        for _ in 0..<(SuggestionPanel.maxEntries + 5) { capped.apply(.ready(a, .manual, t0, firedAt: t0)) }
        expectEqual(capped.entries.count, SuggestionPanel.maxEntries, "history is capped")

        p.apply(.idle)
        expect(p.shown == nil && p.entries.isEmpty && p.running == nil && p.failure == nil, "idle (reset) clears")
    }
}
