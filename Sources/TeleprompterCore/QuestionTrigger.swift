import Foundation

/// Decides when the other side has asked a question. Feed it every appended
/// piece of text; call `tick` periodically. Returns the question once, after
/// `quiet` seconds without further text from the other side.
public struct QuestionTrigger: Sendable {
    public static let quiet: TimeInterval = 2
    private var tail = ""                  // recent other-side text
    private var pending: String?
    private var lastOtherAt: Date?

    public init() {}

    public mutating func observe(_ d: TextDelta, now: Date) {
        guard d.track == .others || d.track == .room else { return }
        // A revised line replaces the tail's last `replaced` characters.
        tail = String(tail.dropLast(min(d.replaced, tail.count)))
        // A new WLK line's delta is trimmed, so it can start right after the
        // previous sentence's "?" or "."; keep the sentence boundary visible.
        if let last = tail.last, ".?!".contains(last), let first = d.text.first, !first.isWhitespace {
            tail += " "
        }
        tail += d.text
        if tail.count > 600 { tail = String(tail.suffix(600)) }
        lastOtherAt = now
        guard d.text.contains("?") else { return }
        // The latest completed sentence that ends with "?".
        guard let qEnd = tail.lastIndex(of: "?") else { return }
        let upTo = String(tail[...qEnd])
        if let question = Timeline.sentences(upTo).last, question.hasSuffix("?") {
            pending = question
        }
    }

    public mutating func tick(now: Date) -> String? {
        guard let q = pending, let last = lastOtherAt, now.timeIntervalSince(last) >= Self.quiet else { return nil }
        pending = nil
        return q
    }

    public mutating func reset() {
        tail = ""; pending = nil; lastOtherAt = nil
    }
}
