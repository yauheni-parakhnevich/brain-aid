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

        // A pending "?" revised into "." no longer fires.
        var stale = QuestionTrigger()
        stale.observe(TextDelta(track: .others, text: "Is it ready?", at: 0), now: at(20))
        stale.observe(TextDelta(track: .others, text: ".", at: 0, replaced: 1), now: at(20.5))
        expectEqual(stale.tick(now: at(25)), nil, "question revised away")

        // A revision of the tail's end does not add a sentence-boundary space:
        // "We run v2.5 now" → "We run v2.1?" is "We run v2.1?", not "We run v2. 1?".
        var tt = TrackTranscript(track: .others)
        var v = QuestionTrigger()
        for d in tt.apply([WLKLine(speaker: 1, text: "We run v2.5 now", start: 0, end: 2)]) { v.observe(d, now: at(30)) }
        let vd = tt.apply([WLKLine(speaker: 1, text: "We run v2.1?", start: 0, end: 3)])
        expectEqual(vd, [TextDelta(track: .others, text: "1?", at: 3, replaced: 5)], "fixture")
        for d in vd { v.observe(d, now: at(31)) }
        expectEqual(v.tick(now: at(35)), "We run v2.1?", "whole sentence, not \"1?\"")
    }

    suite("QuestionTrigger fired question revised") {
        let t0 = Date(timeIntervalSince1970: 1_796_720_400)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var tt = TrackTranscript(track: .others)
        var q = QuestionTrigger()
        for d in tt.apply([WLKLine(speaker: 1, text: "How big is the cluster? Roughly", start: 0, end: 2)]) {
            q.observe(d, now: at(0))
        }
        expectEqual(q.tick(now: at(3)), "How big is the cluster?")

        // WLK revises the line across the already-fired question.
        let revised = tt.apply([WLKLine(speaker: 1, text: "How big is the Kafka cluster? Roughly speaking",
                                        start: 0, end: 4)])
        expectEqual(revised, [TextDelta(track: .others, text: "Kafka cluster? Roughly speaking", at: 4, replaced: 16)],
                    "fixture")
        for d in revised { q.observe(d, now: at(4)) }
        expectEqual(q.tick(now: at(7)), nil, "a revised, already-fired question does not fire again")

        // A genuinely new question after it still fires.
        for d in tt.apply([WLKLine(speaker: 1, text: "How big is the Kafka cluster? Roughly speaking. Who runs it?",
                                   start: 0, end: 6)]) {
            q.observe(d, now: at(8))
        }
        expectEqual(q.tick(now: at(10)), "Who runs it?")

        // Revising the fired question away lets a new one at the same place fire.
        var r = QuestionTrigger()
        r.observe(TextDelta(track: .others, text: "Is it ready?", at: 0), now: at(20))
        expectEqual(r.tick(now: at(22)), "Is it ready?")
        r.observe(TextDelta(track: .others, text: ". Why?", at: 0, replaced: 7), now: at(23))
        expectEqual(r.tick(now: at(25)), "Why?", "fired text replaced, so the new question is new")

        // Tail trimming keeps the fired position: long speech after a fired
        // question doesn't make it fire again, and a later question still fires.
        var long = QuestionTrigger()
        long.observe(TextDelta(track: .others, text: "Ready?", at: 0), now: at(30))
        expectEqual(long.tick(now: at(32)), "Ready?")
        long.observe(TextDelta(track: .others, text: String(repeating: " blah", count: 130), at: 0), now: at(33))
        expectEqual(long.tick(now: at(36)), nil)
        long.observe(TextDelta(track: .others, text: ". Done?", at: 0), now: at(37))
        expectEqual(long.tick(now: at(40)), "Done?")
    }
}
