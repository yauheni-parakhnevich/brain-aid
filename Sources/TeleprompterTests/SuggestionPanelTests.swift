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
        expectEqual(p.shown?.suggestion, b, "replaced by the newer one")
        expectEqual(p.shown?.at, t1)

        p.apply(.idle)
        expect(p.shown == nil && p.running == nil && p.failure == nil, "idle (reset) clears")
    }
}
