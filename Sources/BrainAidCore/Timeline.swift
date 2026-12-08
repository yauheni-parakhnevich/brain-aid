import Foundation

public struct TimelineEntry: Equatable, Sendable, Identifiable {
    public var track: LiveTrack
    public var time: Double          // recording seconds
    public var text: String
    /// Stable while text grows: a turn keeps its first sentence's track and time.
    public var id: String { "\(track)-\(String(format: "%.3f", time))" }
    public init(track: LiveTrack, time: Double, text: String) {
        self.track = track; self.time = time; self.text = text
    }
}

public enum Timeline {
    /// Recording time as "mm:ss", or "h:mm:ss" from one hour on.
    public static func mark(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// Splits after `.`, `?` or `!` when followed by whitespace or the end.
    public static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let chars = Array(text)
        for (i, c) in chars.enumerated() {
            cur.append(c)
            let atBoundary = ".?!".contains(c) && (i + 1 == chars.count || chars[i + 1].isWhitespace)
            if atBoundary {
                let s = cur.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { out.append(s) }
                cur = ""
            }
        }
        let rest = cur.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { out.append(rest) }
        return out
    }

    /// All tracks' utterances as display turns, in time order.
    public static func turns(_ utterances: [Utterance]) -> [TimelineEntry] {
        var pieces: [TimelineEntry] = []
        for u in utterances {
            let chars = Array(u.text)
            var cursor = 0
            for p in sentences(u.text) {
                // Find where this sentence starts in the text (sentences are trimmed).
                let first = p.first!
                while cursor < chars.count && chars[cursor] != first { cursor += 1 }
                pieces.append(TimelineEntry(track: u.track, time: u.time(at: cursor), text: p))
                cursor += p.count
            }
        }
        // Stable sort: ties keep insertion order.
        let sorted = pieces.enumerated()
            .sorted { $0.element.time != $1.element.time ? $0.element.time < $1.element.time : $0.offset < $1.offset }
            .map(\.element)
        var turns: [TimelineEntry] = []
        for p in sorted {
            if let last = turns.last, last.track == p.track {
                turns[turns.count - 1].text += " " + p.text
            } else {
                turns.append(p)
            }
        }
        return turns
    }
}
