import Foundation
import TeleprompterCore

func questionTriggerTests() {
    suite("QuestionTrigger") {
        let t0 = Date(timeIntervalSince1970: 1_796_720_400)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var q = QuestionTrigger()

        // Statement only: never fires.
        q.observe(TextDelta(track: .others, text: "Is the deploy done.", at: 0), now: at(0))
        expectEqual(q.tick(now: at(5)), nil, "question word without ? does not count")

        // Question split across deltas, then more speech: fires 2 s after the last Others text.
        q.observe(TextDelta(track: .others, text: " And how big is the", at: 0), now: at(10))
        q.observe(TextDelta(track: .others, text: " Kafka cluster? Roughly", at: 0), now: at(11))
        expectEqual(q.tick(now: at(12)), nil, "still talking")
        q.observe(TextDelta(track: .others, text: " speaking.", at: 0), now: at(12.5))
        expectEqual(q.tick(now: at(14)), nil, "1.5 s quiet")
        expectEqual(q.tick(now: at(14.5)), "And how big is the Kafka cluster?")
        expectEqual(q.tick(now: at(20)), nil, "fires once")

        // You speaking does not trigger, and does not block.
        q.observe(TextDelta(track: .you, text: "Can I ask something?", at: 0), now: at(30))
        expectEqual(q.tick(now: at(40)), nil)

        // Two questions in one burst → the latest one.
        q.observe(TextDelta(track: .others, text: " Who owns it? When does it ship?", at: 0), now: at(50))
        expectEqual(q.tick(now: at(52)), "When does it ship?")

        // Mic-only rooms count as the other side.
        q.observe(TextDelta(track: .room, text: "Any blockers?", at: 0), now: at(60))
        expectEqual(q.tick(now: at(62)), "Any blockers?")

        q.observe(TextDelta(track: .others, text: "Ready?", at: 0), now: at(70))
        q.reset()
        expectEqual(q.tick(now: at(80)), nil, "reset clears pending")
    }

    suite("QuestionTrigger revision") {
        let t0 = Date(timeIntervalSince1970: 1_796_720_400)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var q = QuestionTrigger()
        q.observe(TextDelta(track: .others, text: "How big is the cluster.", at: 0), now: at(0))
        q.observe(TextDelta(track: .others, text: "?", at: 0, replaced: 1), now: at(1))
        expectEqual(q.tick(now: at(2.5)), nil, "1.5 s quiet")
        expectEqual(q.tick(now: at(3)), "How big is the cluster?")

        // replaced is bounded by the tail's length.
        var r = QuestionTrigger()
        r.observe(TextDelta(track: .others, text: "Ok?", at: 0, replaced: 50), now: at(10))
        expectEqual(r.tick(now: at(12)), "Ok?")
    }
}
