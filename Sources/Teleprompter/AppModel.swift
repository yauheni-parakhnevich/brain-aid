import Foundation
import SwiftUI
import TeleprompterCore

enum RecorderState: Equatable {
    case unavailable
    case idle
    case recording(folder: String, micOnly: Bool)
}

@MainActor
final class AppModel: ObservableObject {
    @Published var recorder: RecorderState = .unavailable
    @Published var stopping = false                  // control `stop` still running (whisper)
    @Published var wlk: WLKState = .starting
    @Published var turns: [TimelineEntry] = []
    @Published var follow = true
    @Published var lastError: String?

    let config = TeleprompterConfig.load()
    private var service: WLKService?
    private var subscriber: AudioSubscriber?
    private var transcriber: LiveTranscriber?
    private var started = false

    func start() {
        guard !started else { return }
        started = true

        let port = config.wlkPort
        let transcriber = LiveTranscriber(
            makeSession: { _ in WLKSession(port: port) },
            onUtterances: { [weak self] utterances in
                // WLK lines can run for minutes: display sentence-split turns.
                let turns = Timeline.turns(utterances)
                Task { @MainActor in self?.turns = turns }
            },
            onDelta: { _ in },        // stage 3: suggestion trigger
            onProblem: { [weak self] problem in
                Task { @MainActor in self?.lastError = problem }
            })
        self.transcriber = transcriber

        let service = WLKService(config: config) { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                self.wlk = state
                // A (re)started WLK lifts the per-track backoff and non-PCM latch.
                if case .ready = state { await self.transcriber?.resetBackoff() }
            }
        }
        service.start()
        self.service = service

        let subscriber = AudioSubscriber(socketPath: config.audioSocketPath)
        subscriber.start()
        self.subscriber = subscriber
        Task { [weak self] in
            for await event in subscriber.events {
                switch event {
                case .connected:
                    await MainActor.run { self?.recorder = .idle }
                case .disconnected:
                    await transcriber.disconnected()
                    await MainActor.run { self?.recorder = .unavailable }
                case .item(let item):
                    if case .event(let e) = item { await MainActor.run { self?.apply(e) } }
                    await transcriber.handle(item)
                }
            }
        }
    }

    func shutdown() {
        service?.stop()
        subscriber?.stop()
    }

    private func apply(_ e: LiveEvent) {
        switch e.event {
        case "started": recorder = .recording(folder: e.folder ?? "", micOnly: e.micOnly ?? false)
        case "stopped": recorder = .idle
        case "state":
            if e.recording != true { recorder = .idle }   // `started` follows when recording
        default: break
        }
    }

    func startRecording(micOnly: Bool) { send(micOnly ? .startMicOnly : .start) }

    /// Returns at once: the UI follows `audio.sock` events. The control reply
    /// only arrives after hearingaid has transcribed, so `stopping` stays true
    /// until then and Start stays disabled.
    func stopRecording() {
        stopping = true
        send(.stop) { [weak self] in self?.stopping = false }
    }

    private func send(_ cmd: RecorderControl.Command, done: (@MainActor @Sendable () -> Void)? = nil) {
        let path = config.controlSocketPath
        Task.detached { [weak self] in
            let result = RecorderControl.send(cmd, socketPath: path)
            await MainActor.run {
                switch result {
                case .success(let r) where !r.ok: self?.lastError = r.message
                case .failure(let e): self?.lastError = e.localizedDescription
                default: self?.lastError = nil
                }
                done?()
            }
        }
    }
}
