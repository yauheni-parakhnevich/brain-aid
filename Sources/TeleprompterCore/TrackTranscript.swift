import Foundation

/// Character `offset` in an utterance's text began at recording time `time`.
public struct TextMark: Equatable, Sendable {
    public var offset: Int
    public var time: Double
    public init(offset: Int, time: Double) { self.offset = offset; self.time = time }
}

/// A committed stretch of speech, in seconds from the recording's start.
/// `marks` remember when each appended piece of text arrived, so sentence
/// times stay fixed as a WLK line keeps growing (re-interpolating over the
/// line's moving end would make turn order flicker).
public struct Utterance: Equatable, Sendable {
    public var track: LiveTrack
    public var start: Double
    public var end: Double
    public var text: String
    public var marks: [TextMark]
    public init(track: LiveTrack, start: Double, end: Double, text: String, marks: [TextMark] = []) {
        self.track = track; self.start = start; self.end = end; self.text = text
        self.marks = marks.isEmpty ? [TextMark(offset: 0, time: start)] : marks
    }

    /// Time at which the character at `offset` was spoken (best estimate).
    public func time(at offset: Int) -> Double {
        marks.last { $0.offset <= offset }?.time ?? start
    }
}

/// Text newly appended to a track; `at` is the line's end time (recording seconds).
/// When WLK revises the last line in place, `replaced` is the number of
/// trailing characters of the track's previously emitted text that `text`
/// replaces (0 for a plain append).
public struct TextDelta: Equatable, Sendable {
    public var track: LiveTrack
    public var text: String
    public var at: Double
    public var replaced: Int = 0
    public init(track: LiveTrack, text: String, at: Double, replaced: Int = 0) {
        self.track = track; self.text = text; self.at = at; self.replaced = replaced
    }
}

/// One track's transcript across WLK sessions. Each session's line times
/// start at 0, so a session carries an anchor: its offset from the recording
/// start. Ended sessions are archived and never overwritten by a later
/// session's resent `lines`.
public struct TrackTranscript: Sendable {
    public let track: LiveTrack
    private var archive: [Utterance] = []
    private var current: [Utterance] = []
    private var anchor: Double = 0

    public init(track: LiveTrack) { self.track = track }

    public mutating func beginSession(anchor: Double) {
        endSession()
        self.anchor = anchor
    }

    public mutating func endSession() {
        archive += current
        current = []
    }

    /// Replaces the current session's lines with `lines` (WLK resends all of
    /// them) and returns the text appended since the previous update. A
    /// revision of the last line yields a delta with `replaced` set; revisions
    /// of earlier lines yield none (their text is no longer at the end of the
    /// emitted stream).
    public mutating func apply(_ lines: [WLKLine]) -> [TextDelta] {
        let next = lines
            .filter { $0.speaker != -2 }
            .map { ($0, $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.1.isEmpty }
            .map { line, text in
                Utterance(track: track, start: anchor + line.start, end: anchor + line.end, text: text)
            }
        // WLK resends the full list, so a shorter one mid-session is not a
        // real shrink; applying it would wipe marks and re-emit text later.
        // Assumes WLK diarization is off: with it on, lines can be re-split
        // or merged and a legitimately shorter list would be ignored.
        guard next.count >= current.count else { return [] }
        var deltas: [TextDelta] = []
        var updated: [Utterance] = []
        for (i, var u) in next.enumerated() {
            guard i < current.count else {                       // brand-new line
                deltas.append(TextDelta(track: track, text: u.text, at: u.end))
                updated.append(u)
                continue
            }
            let old = current[i]
            if u.text.hasPrefix(old.text) {
                let suffix = String(u.text.dropFirst(old.text.count))
                u.marks = old.marks
                if !suffix.trimmingCharacters(in: .whitespaces).isEmpty {
                    u.marks.append(TextMark(offset: old.text.count, time: old.end))
                    deltas.append(TextDelta(track: track, text: suffix, at: u.end))
                }
            } else {                                             // revised, not extended
                let common = zip(u.text, old.text).prefix { $0 == $1 }.count
                if i == current.count - 1 {
                    deltas.append(TextDelta(track: track, text: String(u.text.dropFirst(common)), at: u.end,
                                            replaced: old.text.count - common))
                }
                let kept = old.marks.filter { $0.offset <= common }
                u.marks = kept.isEmpty ? [TextMark(offset: 0, time: u.start)] : kept
            }
            updated.append(u)
        }
        current = updated
        return deltas
    }

    public var utterances: [Utterance] { archive + current }
}
