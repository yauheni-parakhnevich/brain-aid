import Foundation

public enum SuggestionState: Equatable, Sendable {
    case idle
    case running(SuggestionTrigger)
    /// The suggestion, its trigger, when it arrived, and when the trigger
    /// fired (the time a log entry is stamped with).
    case ready(Suggestion, SuggestionTrigger, Date, firedAt: Date)
    case failed(String)
}

public actor Suggester {
    public typealias Build = @Sendable () async -> SuggestionRequest

    private let runner: SuggestionRunner
    private let onState: @Sendable (SuggestionState) -> Void
    private var task: Task<Void, Never>?
    private var pending: (SuggestionTrigger, Date, Build)?
    private var generation = 0

    public init(runner: SuggestionRunner, onState: @escaping @Sendable (SuggestionState) -> Void) {
        self.runner = runner
        self.onState = onState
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
            let request = await build()
            let state: SuggestionState?
            do {
                let out = try await runner.run(request)
                state = .ready(SuggestionParser.parse(out, allowedNotes: request.allowedNotes).oneKind(for: trigger),
                               trigger, Date(), firedAt: firedAt)
            } catch SuggesterError.cancelled {
                state = nil
            } catch is CancellationError {
                state = nil
            } catch {
                state = .failed(String(describing: error))
            }
            self.finished(gen, state)
        }
    }

    private func finished(_ gen: Int, _ state: SuggestionState?) {
        guard gen == generation else { return }      // superseded by a manual request or cancel()
        task = nil
        if let state { onState(state) }
        if let (t, f, b) = pending {
            pending = nil
            start(t, f, b)
        }
    }
}
