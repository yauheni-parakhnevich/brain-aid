import Foundation

public enum SuggestionState: Equatable, Sendable {
    case idle
    case running(SuggestionTrigger)
    /// The suggestion, its trigger, when it arrived, and when the trigger
    /// fired (the time a log entry is stamped with).
    case ready(Suggestion, SuggestionTrigger, Date, firedAt: Date)
    case failed(String)
}

/// One finished call, for the journal: what was asked, what came back.
public struct SuggestionRun: Sendable {
    public var trigger: SuggestionTrigger
    public var firedAt: Date
    public var startedAt: Date
    public var finishedAt: Date
    public var request: SuggestionRequest
    /// The model's raw output; nil when the call failed.
    public var output: String?
    /// What was shown (after `oneKind`); nil when the call failed.
    public var suggestion: Suggestion?
    public var error: String?
    public init(trigger: SuggestionTrigger, firedAt: Date, startedAt: Date, finishedAt: Date, request: SuggestionRequest,
                output: String?, suggestion: Suggestion?, error: String?) {
        self.trigger = trigger; self.firedAt = firedAt; self.startedAt = startedAt; self.finishedAt = finishedAt
        self.request = request; self.output = output; self.suggestion = suggestion; self.error = error
    }
}

public actor Suggester {
    public typealias Build = @Sendable () async -> SuggestionRequest

    private let runner: SuggestionRunner
    private let onState: @Sendable (SuggestionState) -> Void
    private let onRun: (@Sendable (SuggestionRun) -> Void)?
    private var task: Task<Void, Never>?
    private var pending: (SuggestionTrigger, Date, Build)?
    private var generation = 0

    /// `onRun` gets every call that finished or failed and was not
    /// superseded (a cancelled call is not reported).
    public init(runner: SuggestionRunner, onState: @escaping @Sendable (SuggestionState) -> Void,
                onRun: (@Sendable (SuggestionRun) -> Void)? = nil) {
        self.runner = runner
        self.onState = onState
        self.onRun = onRun
    }

    /// `firedAt` is when the trigger fired; it comes back in `.ready`.
    public func request(_ trigger: SuggestionTrigger, firedAt: Date = Date(), build: @escaping Build) {
        switch trigger {
        case .manual:
            pending = nil
            task?.cancel()
            start(trigger, firedAt, build)
        case .question:
            if task != nil { pending = (trigger, firedAt, build) } else { start(trigger, firedAt, build) }
        }
    }

    /// Stops the running call (its result is discarded), drops any pending
    /// request and reports `.idle`. For shutdown and a new recording.
    public func cancel() {
        generation += 1                              // a late finish of the old task is ignored
        task?.cancel()
        task = nil
        pending = nil
        onState(.idle)
    }

    private func start(_ trigger: SuggestionTrigger, _ firedAt: Date, _ build: @escaping Build) {
        generation += 1
        let gen = generation
        onState(.running(trigger))
        let runner = self.runner
        task = Task {
            let startedAt = Date()
            let request = await build()
            let state: SuggestionState?
            var run: SuggestionRun?
            do {
                let out = try await runner.run(request)
                let suggestion = SuggestionParser.parse(out, allowedNotes: request.allowedNotes).oneKind(for: trigger)
                let now = Date()
                state = .ready(suggestion, trigger, now, firedAt: firedAt)
                run = SuggestionRun(trigger: trigger, firedAt: firedAt, startedAt: startedAt, finishedAt: now,
                                    request: request, output: out, suggestion: suggestion, error: nil)
            } catch SuggesterError.cancelled {
                state = nil
            } catch is CancellationError {
                state = nil
            } catch {
                let why = String(describing: error)
                state = .failed(why)
                run = SuggestionRun(trigger: trigger, firedAt: firedAt, startedAt: startedAt, finishedAt: Date(),
                                    request: request, output: nil, suggestion: nil, error: why)
            }
            self.finished(gen, state, run)
        }
    }

    private func finished(_ gen: Int, _ state: SuggestionState?, _ run: SuggestionRun?) {
        guard gen == generation else { return }      // superseded by a manual request or cancel()
        task = nil
        if let run { onRun?(run) }
        if let state { onState(state) }
        if let (t, f, b) = pending {
            pending = nil
            start(t, f, b)
        }
    }
}
