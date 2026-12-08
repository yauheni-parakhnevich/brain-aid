import Foundation

/// Decides when the other side has asked a question. Feed it every appended
/// or revised piece of text; call `tick` periodically. Returns the question
/// once, after `quiet` seconds without further text from the other side.
public struct QuestionTrigger: Sendable {
    public static let quiet: TimeInterval = 2
    private static let maxTail = 600
    private var tail = ""                       // recent other-side text
    private var pending: (text: String, start: Int)?
    private var firedEnd = 0                    // tail offset just past the last fired question
    private var lastOtherAt: Date?

    public init() {}

    public mutating func observe(_ d: TextDelta, now: Date) {
        guard d.track == .others || d.track == .room else { return }
        // A revised line replaces the tail's last `replaced` characters.
        tail = String(tail.dropLast(min(d.replaced, tail.count)))
        // A new WLK line's delta is trimmed, so it can start right after the
        // previous sentence's "?" or "."; keep the sentence boundary visible.
        // A revision continues the same line, so it needs no space.
        if d.replaced == 0, let last = tail.last, ".?!".contains(last), let first = d.text.first, !first.isWhitespace {
            tail += " "
        }
        tail += d.text
        if tail.count > Self.maxTail {
            let cut = tail.count - Self.maxTail
            tail = String(tail.suffix(Self.maxTail))
            firedEnd = max(0, firedEnd - cut)
        }
        lastOtherAt = now
        // Recompute from the tail every time: a revision can remove the "?".
        pending = nil
        // The latest completed sentence that ends with "?", unless it starts
        // inside an already-fired question (a revision of it).
        guard let qEnd = tail.lastIndex(of: "?") else { return }
        let upTo = String(tail[...qEnd])
        guard let question = Timeline.sentences(upTo).last, question.hasSuffix("?") else { return }
        let start = upTo.count - question.count      // sentences are trimmed, so a suffix of upTo
        if start >= firedEnd, Self.isSubstantive(question) { pending = (question, start) }
    }

    public mutating func tick(now: Date) -> String? {
        guard let q = pending, let last = lastOtherAt, now.timeIntervalSince(last) >= Self.quiet else { return nil }
        pending = nil
        firedEnd = q.start + q.text.count
        return q.text
    }

    /// ASR emits stray "?" and one-word tags ("Right?"); a question needs
    /// at least two words that contain letters.
    static func isSubstantive(_ question: String) -> Bool {
        question.split(whereSeparator: \.isWhitespace)
            .filter { $0.contains(where: \.isLetter) }
            .count >= 2
    }

    public mutating func reset() {
        tail = ""; pending = nil; firedEnd = 0; lastOtherAt = nil
    }
}
