import Foundation
import TeleprompterCore

func timelineTests() {
    suite("Timeline marks") {
        expectEqual(Timeline.mark(0), "00:00")
        expectEqual(Timeline.mark(65.9), "01:05")
        expectEqual(Timeline.mark(3599), "59:59")
        expectEqual(Timeline.mark(3600), "1:00:00")
        expectEqual(Timeline.mark(3725), "1:02:05")
        expectEqual(Timeline.mark(-3), "00:00")
    }
    suite("Timeline") {
        expectEqual(Timeline.sentences("Hi there. How are you? Fine!  ok"),
                    ["Hi there.", "How are you?", "Fine!", "ok"])
        expectEqual(Timeline.sentences("v1.2 is out."), ["v1.2 is out."], "no split inside a token")

        // Others speaks 0–20 s in one paragraph; the second sentence arrived at
        // 7 s (mark at its offset, 21). You answers at 5 s, in between.
        let others = Utterance(track: .others, start: 0, end: 20,
                               text: "First question here? Then a long explanation follows now.",
                               marks: [TextMark(offset: 0, time: 0), TextMark(offset: 21, time: 7)])
        let you = Utterance(track: .you, start: 5, end: 6, text: "Yes.")
        let turns = Timeline.turns([others, you])
        expectEqual(turns.map(\.track), [.others, .you, .others])
        expectEqual(turns.map(\.text), ["First question here?", "Yes.", "Then a long explanation follows now."])
        expectEqual(turns.first?.time, 0)

        // Consecutive same-track sentences merge into one turn.
        let merged = Timeline.turns([Utterance(track: .you, start: 0, end: 4, text: "One. Two.")])
        expectEqual(merged.count, 1)
        expectEqual(merged.first?.text, "One. Two.")
        expectEqual(merged.first?.id, "you-0.000")

        // Stability: as a line grows, earlier sentences keep their time and order.
        var tt = TrackTranscript(track: .others)
        tt.beginSession(anchor: 0)
        _ = tt.apply([WLKLine(speaker: 1, text: " Is it done?", start: 0.5, end: 2)])
        // You speaks at 1.5 s: after the first sentence (0.5 s), before the appended one (2 s).
        let youLine = Utterance(track: .you, start: 1.5, end: 1.75, text: "Almost.")
        let before = Timeline.turns(tt.utterances + [youLine])
        _ = tt.apply([WLKLine(speaker: 1, text: " Is it done? Then ship it now please.", start: 0.5, end: 30)])
        let after = Timeline.turns(tt.utterances + [youLine])
        expectEqual(before.map(\.text), ["Is it done?", "Almost."])
        expectEqual(after.map(\.text), ["Is it done?", "Almost.", "Then ship it now please."])
        expectEqual(after.first?.time, before.first?.time, "first sentence time is stable")
        expectEqual(after.last?.time, 2, "appended sentence starts at the previous end")
    }

    suite("Timeline trims newlines") {
        expectEqual(Timeline.sentences("One.\nTwo.\n"), ["One.", "Two."])
        let turns = Timeline.turns([Utterance(track: .you, start: 0, end: 2, text: "Done.\nNext",
                                              marks: [TextMark(offset: 0, time: 0), TextMark(offset: 6, time: 1)])])
        expectEqual(turns.map(\.text), ["Done. Next"])
    }
}
