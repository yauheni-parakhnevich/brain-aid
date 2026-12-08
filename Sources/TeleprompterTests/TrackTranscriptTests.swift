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
}
