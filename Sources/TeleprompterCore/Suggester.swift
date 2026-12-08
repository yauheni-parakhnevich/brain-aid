import Foundation

public enum SuggestionState: Equatable, Sendable {
    case idle
    case running(SuggestionTrigger)
    case ready(Suggestion, SuggestionTrigger, Date)
    case failed(String)
}

public actor Suggester {
    public typealias Build = @Sendable () async -> SuggestionRequest

    private let runner: SuggestionRunner
    private let onState: @Sendable (SuggestionState) -> Void
    private var task: Task<Void, Never>?
    private var pending: (SuggestionTrigger, Build)?
    private var generation = 0

    public init(runner: SuggestionRunner, onState: @escaping @Sendable (SuggestionState) -> Void) {
        self.runner = runner
        self.onState = onState
    }

    public func request(_ trigger: SuggestionTrigger, build: @escaping Build) {
        switch trigger {
        case .manual:
            pending = nil
            task?.cancel()
            start(trigger, build)
        case .question:
            if task != nil { pending = (trigger, build) } else { start(trigger, build) }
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

    private func start(_ trigger: SuggestionTrigger, _ build: @escaping Build) {
        generation += 1
        let gen = generation
        onState(.running(trigger))
        let runner = self.runner
        task = Task {
            let request = await build()
            let state: SuggestionState?
            do {
                let out = try await runner.run(request)
                state = .ready(SuggestionParser.parse(out, allowedNotes: request.allowedNotes), trigger, Date())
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
        if let (t, b) = pending {
            pending = nil
            start(t, b)
        }
    }
}
