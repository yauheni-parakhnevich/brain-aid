import Foundation
import SwiftUI
import TeleprompterCore

@MainActor
final class AppModel: ObservableObject {
    @Published var recorder = RecorderStatus()
    @Published var wlk: WLKState = .starting
    @Published var turns: [TimelineEntry] = []
    @Published var follow = true
    @Published var lastError: String?           // control command errors
    @Published var transcriberProblem: String?  // cleared when WLK is (again) ready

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
                Task { @MainActor in self?.transcriberProblem = problem }
            })
        self.transcriber = transcriber

        let service = WLKService(config: config) { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                self.wlk = state
                // A (re)started WLK lifts the per-track backoff and non-PCM latch.
                if case .ready = state {
                    self.transcriberProblem = nil
                    await self.transcriber?.resetBackoff()
                }
            }
        }
        service.start()
        self.service = service

        let subscriber = AudioSubscriber(socketPath: config.audioSocketPath)
        subscriber.start()
        self.subscriber = subscriber
        // Off the main actor: audio frames go straight to the transcriber.
        // Only events hop to the main actor, awaited so they stay in order.
        Task.detached { [weak self] in
            for await event in subscriber.events {
                switch event {
                case .connected:
                    await self?.recorderConnected(true)
                case .disconnected:
                    await transcriber.disconnected()
                    await self?.recorderConnected(false)
                case .item(let item):
                    if case .event(let e) = item { await self?.apply(e) }
                    await transcriber.handle(item)
                }
            }
        }
    }

    func shutdown() {
        service?.stop()
        subscriber?.stop()
    }

    private func recorderConnected(_ up: Bool) {
        if up { recorder.connected() } else { recorder.disconnected() }
        probeIfNeeded()
    }

    private func apply(_ e: LiveEvent) {
        recorder.apply(e)
        probeIfNeeded()
    }

    func startRecording(micOnly: Bool) { send(micOnly ? .startMicOnly : .start) }

    func stopRecording() { send(.stop) }

    /// Returns at once; the reply arrives on a control thread. hearingaid
    /// handles one command at a time, and `stop` (or anything queued behind
    /// it) only answers after post-processing — minutes. Until then the
    /// header says so and the buttons stay disabled.
    private func send(_ cmd: RecorderControl.Command) {
        guard let token = recorder.begin(cmd) else { return }
        RecorderControl.perform(cmd, socketPath: config.controlSocketPath) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let r) where !r.ok: self.lastError = r.message
                case .failure(let e): self.lastError = e.localizedDescription
                default: self.lastError = nil
                }
                self.recorder.replied(token, gotReply: (try? result.get()) != nil)
                self.probeIfNeeded()
            }
        }
    }

    /// After a `stopped` (from the app or elsewhere), asks hearingaid for its
    /// status: the reply only comes once post-processing is done. A failed
    /// probe is retried after 5 s. Probes never touch `lastError`.
    private func probeIfNeeded() {
        guard recorder.shouldProbe else { return }
        let epoch = recorder.probeStarted()
        RecorderControl.perform(.status, socketPath: config.controlSocketPath) { [weak self] result in
            let answered = (try? result.get()) != nil
            Task { @MainActor in
                if !answered { try? await Task.sleep(nanoseconds: 5_000_000_000) }
                guard let self else { return }
                self.recorder.probeFinished(epoch, gotReply: answered)
                self.probeIfNeeded()
            }
        }
    }
}
