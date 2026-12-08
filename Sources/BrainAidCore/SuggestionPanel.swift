import Foundation

/// What the suggestion feed shows: every ready suggestion, newest first. A
/// call that is running or has failed leaves the feed as it is; a reset
/// (`.idle`, e.g. a new recording) clears it.
public struct SuggestionPanel: Equatable, Sendable {
    public struct Shown: Equatable, Sendable, Identifiable {
        public var id: Int
        public var suggestion: Suggestion
        public var trigger: SuggestionTrigger
        /// When the suggestion arrived.
        public var at: Date
        /// When its trigger fired: what the feed's time mark shows.
        public var firedAt: Date
    }

    /// Oldest entries beyond this are dropped.
    public static let maxEntries = 100

    public private(set) var state: SuggestionState = .idle
    /// Newest first.
    public private(set) var entries: [Shown] = []
    private var nextID = 0

    public init() {}

    /// The newest suggestion.
    public var shown: Shown? { entries.first }

    public mutating func apply(_ s: SuggestionState) {
        state = s
        switch s {
        case .ready(let suggestion, let trigger, let at, let firedAt):
            entries.insert(Shown(id: nextID, suggestion: suggestion, trigger: trigger, at: at, firedAt: firedAt), at: 0)
            nextID += 1
            if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        case .idle: entries = []
        case .running, .failed: break
        }
    }

    /// The trigger of the call in flight, if any.
    public var running: SuggestionTrigger? {
        if case .running(let t) = state { return t }
        return nil
    }

    /// Why the latest call failed; nil once another starts or succeeds.
    public var failure: String? {
        if case .failed(let why) = state { return why }
        return nil
    }
}
