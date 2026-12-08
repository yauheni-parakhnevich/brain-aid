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

        // Stray "?" or one-word fragments from ASR are not questions.
        q.observe(TextDelta(track: .others, text: " ?", at: 0), now: at(64))
        expectEqual(q.tick(now: at(67)), nil, "bare ? ignored")
        q.observe(TextDelta(track: .others, text: " So. -- ?", at: 0), now: at(68))
        expectEqual(q.tick(now: at(71)), nil, "punctuation-only ? ignored")
        q.observe(TextDelta(track: .others, text: " Right?", at: 0), now: at(72))
        expectEqual(q.tick(now: at(75)), nil, "one-word ? ignored")

        q.observe(TextDelta(track: .others, text: "Ready to go?", at: 0), now: at(76))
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
        r.observe(TextDelta(track: .others, text: "Ok then?", at: 0, replaced: 50), now: at(10))
        expectEqual(r.tick(now: at(12)), "Ok then?")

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

        // A revision reaching back to the fired question's first character
        // (whole-line delta) still doesn't re-fire it.
        var tt2 = TrackTranscript(track: .others)
        var w = QuestionTrigger()
        for d in tt2.apply([WLKLine(speaker: 1, text: "How big is the cluster? Roughly", start: 0, end: 2)]) {
            w.observe(d, now: at(20))
        }
        expectEqual(w.tick(now: at(23)), "How big is the cluster?")
        let whole = tt2.apply([WLKLine(speaker: 1, text: "how big is the cluster? Roughly speaking", start: 0, end: 4)])
        expectEqual(whole, [TextDelta(track: .others, text: "how big is the cluster? Roughly speaking", at: 4,
                                      replaced: 31)], "fixture")
        for d in whole { w.observe(d, now: at(24)) }
        expectEqual(w.tick(now: at(27)), nil, "whole-line revision of a fired question")

        // A fired "?" revised into "." and then a new line's question: fires.
        var r = QuestionTrigger()
        r.observe(TextDelta(track: .others, text: "Is it ready?", at: 0), now: at(30))
        expectEqual(r.tick(now: at(32)), "Is it ready?")
        r.observe(TextDelta(track: .others, text: ".", at: 0, replaced: 1), now: at(33))
        r.observe(TextDelta(track: .others, text: "Why not?", at: 0), now: at(33.5))
        expectEqual(r.tick(now: at(36)), "Why not?")

        // Tail trimming shifts the fired position with the text: a question
        // fired near the end of a nearly full tail, then more speech that
        // pushes it out with a new question followed by a statement.
        var long = QuestionTrigger()
        long.observe(TextDelta(track: .others, text: String(repeating: "Blah. ", count: 95) + "All ready?", at: 0),
                     now: at(40))
        expectEqual(long.tick(now: at(42)), "All ready?")
        long.observe(TextDelta(track: .others, text: " Ok. All done? And then we keep talking about other things.",
                               at: 0), now: at(43))
        expectEqual(long.tick(now: at(46)), "All done?", "new question after trimming still fires")
        long.observe(TextDelta(track: .others, text: " More.", at: 0), now: at(47))
        expectEqual(long.tick(now: at(50)), nil, "and only once")
    }
}
