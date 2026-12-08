import Foundation
import TeleprompterCore

func trackTranscriptTests() {
    suite("TrackTranscript") {
        var t = TrackTranscript(track: .others)
        t.beginSession(anchor: 5)

        // Text grows in place inside one line → deltas are the appended suffixes.
        var d = t.apply([WLKLine(speaker: 1, text: " Um,", start: 0.5, end: 1.5)])
        expectEqual(d, [TextDelta(track: .others, text: "Um,", at: 6.5)])
        d = t.apply([WLKLine(speaker: 1, text: " Um, can you hear me?", start: 0.5, end: 3.0)])
        expectEqual(d.map(\.text), [" can you hear me?"])
        let u = t.utterances
        expectEqual(u.map(\.text), ["Um, can you hear me?"])
        expectEqual(u.first?.start, 5.5)
        expectEqual(u.first?.end, 8.0)
        // Marks record when each appended piece began: the previous update's end.
        expectEqual(u.first?.marks, [TextMark(offset: 0, time: 5.5), TextMark(offset: 3, time: 6.5)])

        // Silence entries are ignored; a new line after silence yields its own delta.
        d = t.apply([WLKLine(speaker: 1, text: " Um, can you hear me?", start: 0.5, end: 3.0),
                     WLKLine(speaker: -2, text: "", start: 3.0, end: 40),
                     WLKLine(speaker: 1, text: " Next.", start: 40, end: 41)])
        expectEqual(d, [TextDelta(track: .others, text: "Next.", at: 46)])
        expectEqual(t.utterances.count, 2)
        expectEqual(t.utterances.first?.marks.count, 2, "unchanged line keeps its marks")

        // A revision (not a prefix extension) updates text but emits no delta;
        // marks past the common prefix are dropped.
        d = t.apply([WLKLine(speaker: 1, text: " Um, can you hear me?", start: 0.5, end: 3.0),
                     WLKLine(speaker: 1, text: " Next one.", start: 40, end: 41.5)])
        expectEqual(d, [])
        expectEqual(t.utterances.last?.text, "Next one.")
        expectEqual(t.utterances.last?.marks, [TextMark(offset: 0, time: 45)])

        // A new session (reconnect) starts at 0:00 — earlier text is archived, not lost.
        t.beginSession(anchor: 100)
        d = t.apply([WLKLine(speaker: 1, text: " Back.", start: 0.5, end: 1)])
        expectEqual(d, [TextDelta(track: .others, text: "Back.", at: 101)])
        expectEqual(t.utterances.map(\.text), ["Um, can you hear me?", "Next one.", "Back."])
        expectEqual(t.utterances.last?.start, 100.5)
    }

    suite("TrackTranscript revision keeps mark at the common prefix") {
        var t = TrackTranscript(track: .others)
        t.beginSession(anchor: 0)
        _ = t.apply([WLKLine(speaker: 1, text: " Is it done", start: 0.5, end: 2)])
        _ = t.apply([WLKLine(speaker: 1, text: " Is it done. Ship it", start: 0.5, end: 4)])
        expectEqual(t.utterances.first?.marks, [TextMark(offset: 0, time: 0.5), TextMark(offset: 10, time: 2)])
        // WLK revises the punctuation: common prefix is exactly 10 characters.
        let d = t.apply([WLKLine(speaker: 1, text: " Is it done? Ship it", start: 0.5, end: 4)])
        expectEqual(d, [])
        expectEqual(t.utterances.first?.marks, [TextMark(offset: 0, time: 0.5), TextMark(offset: 10, time: 2)],
                    "mark at the common prefix survives")
        let turns = Timeline.turns(t.utterances + [Utterance(track: .you, start: 1, end: 1.5, text: "Nearly.")])
        expectEqual(turns.map(\.text), ["Is it done?", "Nearly.", "Ship it"])
        expectEqual(turns.last?.time, 2, "second sentence keeps its time")
    }

    suite("TrackTranscript ignores shrinking updates") {
        var t = TrackTranscript(track: .you)
        t.beginSession(anchor: 0)
        let full = [WLKLine(speaker: 1, text: " One", start: 0.5, end: 1),
                    WLKLine(speaker: 1, text: " Two three", start: 2, end: 3)]
        _ = t.apply([WLKLine(speaker: 1, text: " One", start: 0.5, end: 1),
                     WLKLine(speaker: 1, text: " Two", start: 2, end: 2.5)])
        var d = t.apply(full)
        expectEqual(d.map(\.text), [" three"])
        let marks = t.utterances.map(\.marks)
        d = t.apply([])
        expectEqual(d, [], "empty list ignored")
        expectEqual(t.utterances.map(\.text), ["One", "Two three"], "state kept")
        d = t.apply([WLKLine(speaker: 1, text: " One", start: 0.5, end: 1)])
        expectEqual(d, [], "shorter list ignored")
        d = t.apply(full)
        expectEqual(d, [], "no duplicate delta after a short update")
        expectEqual(t.utterances.map(\.marks), marks, "marks unchanged")
    }

    suite("TrackTranscript leading silence entry") {
        var t = TrackTranscript(track: .others)
        t.beginSession(anchor: 10)
        let silence = WLKLine(speaker: -2, text: "", start: 0, end: 0.5)
        var d = t.apply([silence, WLKLine(speaker: 1, text: " Hello", start: 0.5, end: 1)])
        expectEqual(d.map(\.text), ["Hello"])
        d = t.apply([WLKLine(speaker: 1, text: " Hello there", start: 0.5, end: 2)])
        expectEqual(d.map(\.text), [" there"], "silence gone: still an extension")
        d = t.apply([silence, WLKLine(speaker: 1, text: " Hello there", start: 0.5, end: 2),
                     WLKLine(speaker: -2, text: "", start: 2, end: 3),
                     WLKLine(speaker: 1, text: " Again", start: 3, end: 4)])
        expectEqual(d.map(\.text), ["Again"], "silence back: no duplicate")
        expectEqual(t.utterances.map(\.text), ["Hello there", "Again"])
        expectEqual(t.utterances.first?.marks, [TextMark(offset: 0, time: 10.5), TextMark(offset: 5, time: 11)])
        expectEqual(t.utterances.last?.start, 13)
    }
}
