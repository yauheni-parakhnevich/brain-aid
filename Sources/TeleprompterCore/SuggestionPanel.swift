import Foundation

/// What the suggestion cards show. A newer call that is running or has
/// failed does not blank the cards: the last ready suggestion stays until a
/// newer one arrives or the suggester is reset (`.idle`, e.g. a new recording).
public struct SuggestionPanel: Equatable, Sendable {
    public struct Shown: Equatable, Sendable {
        public var suggestion: Suggestion
        public var trigger: SuggestionTrigger
        public var at: Date
    }

    public private(set) var state: SuggestionState = .idle
    /// The last ready suggestion.
    public private(set) var shown: Shown?

    public init() {}

    public mutating func apply(_ s: SuggestionState) {
        state = s
        switch s {
        case .ready(let suggestion, let trigger, let at, _): shown = Shown(suggestion: suggestion, trigger: trigger, at: at)
        case .idle: shown = nil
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
