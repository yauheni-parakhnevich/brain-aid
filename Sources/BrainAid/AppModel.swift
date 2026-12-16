import AppKit
import Foundation
import SwiftUI
import BrainAidCore

@MainActor
final class AppModel: ObservableObject {
    @Published var recorder = RecorderStatus()
    @Published var wlk: WLKState = .starting
    @Published var turns: [TimelineEntry] = []
    @Published var follow = true
    @Published var lastError: String?           // control command errors
    @Published var transcriberProblem: String?  // cleared when WLK is (again) ready

    // Stage 3
    @Published var vaultPath: String?
    /// As stored in `RecentContext.folder`: vault-relative, or absolute
    /// outside the vault. "" means no context folder.
    @Published var contextFolder = ""
    @Published var contextPrompt = ""
    /// Sources suggestions draw on: the context folder, vault search.
    @Published var useFolder = true
    @Published var useVault = true
    @Published var context: ContextBundle = .empty
    @Published var loadingContext = false
    @Published private(set) var recents: [RecentContext]
    @Published var panel = SuggestionPanel()
    @Published var hotkeyProblem: String?
    /// Config and context-folder problems. Separate from `lastError`, which
    /// every successful recorder command clears.
    @Published var settingsProblem: String?
    @Published var showContextSheet = false

    let config: BrainAidConfig
    private var service: WLKService?
    private var subscriber: AudioSubscriber?
    private var transcriber: LiveTranscriber?
    private var started = false
    private var utterances: [Utterance] = []
    /// Fed synchronously from the transcriber so deltas stay in order.
    private let trigger = LockedTrigger()
    private var suggester: Suggester?
    private let hotkey = GlobalHotkey()
    private var triggerTimer: Timer?
    private var recordingFolder: String?
    /// Start of the current (or last) recording: time marks count from it.
    @Published private(set) var recordingStartedAt: Date?
    private var contextGeneration = 0

    init() {
        let (config, error) = BrainAidConfig.loadReporting()
        self.config = config
        recents = config.recentContexts
        if let error { settingsProblem = "can't use config.json, running on defaults: \(error.localizedDescription)" }
    }

    func start() {
        guard !started else { return }
        started = true

        let port = config.wlkPort
        let transcriber = LiveTranscriber(
            makeSession: { _ in WLKSession(port: port) },
            onUtterances: { [weak self] utterances in
                // WLK lines can run for minutes: display sentence-split turns.
                let turns = Timeline.turns(utterances)
                Task { @MainActor in
                    self?.utterances = utterances
                    self?.turns = turns
                }
            },
            onDelta: { [trigger] delta in trigger.observe(delta, now: Date()) },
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

        startSuggestions()
    }

    func shutdown() {
        hotkey.unregister()
        triggerTimer?.invalidate()
        triggerTimer = nil
        if let suggester {
            // Kill a running `claude` before the process exits (bounded wait).
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await suggester.cancel()
                done.signal()
            }
            _ = done.wait(timeout: .now() + 1)
        }
        service?.stop()
        subscriber?.stop()
    }

    private func recorderConnected(_ up: Bool) {
        if up { recorder.connected() } else { recorder.disconnected() }
        probeIfNeeded()
    }

    private func apply(_ e: LiveEvent) {
        recorder.apply(e)
        if e.event == "started" {
            if recordingFolder != e.folder {
                // A new recording: forget the last one's question and suggestion.
                trigger.reset()
                if let suggester { Task { await suggester.cancel() } }
            }
            recordingFolder = e.folder
            recordingStartedAt = e.startedDate
        }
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

// MARK: - Suggestions (stage 3)

extension AppModel {
    private func startSuggestions() {
        // States are delivered in order through one stream: a `.ready`
        // followed at once by `.running` (a pending auto call) must not swap.
        let (states, sink) = AsyncStream<SuggestionState>.makeStream()
        suggester = Suggester(runner: ClaudeRunner(binary: config.claudeBinary, model: config.suggestionModel),
                              onState: { sink.yield($0) },
                              onRun: { [weak self] run in Task { @MainActor in self?.journal(run) } })
        Task { [weak self] in
            for await state in states { self?.suggestionChanged(state) }
        }

        vaultPath = config.vaultPath ?? ObsidianVaults.load().first?.path
        if let recent = config.recentContexts.first {
            applyContext(vault: vaultPath, folder: recent.folder, prompt: recent.prompt,
                         useFolder: recent.useFolder, useVault: recent.useVault, remember: false)
        }

        if let spec = Hotkey.parse(config.hotkey) {
            let status = hotkey.register(spec) { [weak self] in self?.suggestNow() }
            if status != noErr {
                hotkeyProblem = "hotkey \(config.hotkey) is unavailable (error \(status)): set \"hotkey\" in config.json"
            }
        } else {
            hotkeyProblem = "can't parse hotkey \"\(config.hotkey)\""
        }
        // Common modes: keep ticking while a menu, NSOpenPanel or live resize
        // runs the main run loop in another mode.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickTrigger() }
        }
        RunLoop.main.add(timer, forMode: .common)
        triggerTimer = timer
    }

    /// Loads the context folder (off the main thread: a folder outside the
    /// vault can be large) and, on success, remembers it in config.json.
    /// `folder` "" means no context folder.
    func applyContext(vault: String?, folder: String, prompt: String, useFolder: Bool = true, useVault: Bool = true,
                      remember: Bool = true) {
        vaultPath = vault
        contextFolder = folder
        contextPrompt = prompt
        self.useFolder = useFolder
        self.useVault = useVault
        contextGeneration += 1
        let generation = contextGeneration
        guard !folder.isEmpty else {
            context = .empty
            loadingContext = false
            settingsProblem = nil
            if remember { self.remember(vault: vault, nil) }   // keep a vault picked on its own
            return
        }
        guard let url = ContextStore.folderURL(folder, vaultPath: vault) else {
            context = .empty
            loadingContext = false
            settingsProblem = "\(folder) is vault-relative: pick a vault, or choose an absolute folder"
            return
        }
        let vaultRoot = vault.map { URL(fileURLWithPath: BrainAidConfig.expand($0), isDirectory: true) }
        let cap = config.contextCapBytes
        loadingContext = true
        Task {
            let result = await Task.detached { Result { try ContextStore.load(folder: url, vaultRoot: vaultRoot, capBytes: cap) } }.value
            guard generation == self.contextGeneration else { return }   // superseded
            self.loadingContext = false
            switch result {
            case .success(let bundle) where bundle.folder.isEmpty && bundle.insideVault:
                // The vault root typed by hand: refused like Choose… does.
                self.context = .empty
                self.settingsProblem = "\(folder) is the whole vault, which suggestions search anyway: pick a folder inside it"
            case .success(let bundle):
                self.context = bundle
                self.contextFolder = bundle.folder
                if self.contextPrompt.isEmpty, let p = bundle.promptFromFolder { self.contextPrompt = p }
                self.settingsProblem = nil
                if remember { self.remember(vault: vault, RecentContext(folder: bundle.folder, prompt: self.contextPrompt,
                                                                             useFolder: useFolder, useVault: useVault)) }
            case .failure(let error):
                self.context = .empty
                self.settingsProblem = "can't read context folder \(folder): \(error.localizedDescription)"
            }
        }
    }

    /// Removes a folder from Recent (and config.json). The context in use,
    /// if it is that folder, stays until another is applied.
    func forgetRecent(_ folder: String) {
        var (fresh, error) = BrainAidConfig.loadReporting()
        if let error {
            settingsProblem = "config.json not saved: \(error.localizedDescription)"
            return
        }
        fresh.forget(folder: folder)
        if let error = fresh.save() {
            settingsProblem = "can't save config.json: \(error.localizedDescription)"
            return
        }
        recents = fresh.recentContexts
    }

    /// Re-reads config.json so edits made while the app runs are kept, then
    /// saves the vault and the recent context. An unusable file is not touched.
    private func remember(vault: String?, _ ctx: RecentContext?) {
        var (fresh, error) = BrainAidConfig.loadReporting()
        if let error {
            settingsProblem = "config.json not saved: \(error.localizedDescription)"
            return
        }
        fresh.vaultPath = vault
        if let ctx { fresh.remember(ctx) }
        if let error = fresh.save() {
            settingsProblem = "can't save config.json: \(error.localizedDescription)"
            return
        }
        recents = fresh.recentContexts
    }

    func suggestNow() { requestSuggestion(.manual) }

    private func tickTrigger() {
        if let q = trigger.tick(now: Date()) { requestSuggestion(.question(q)) }
    }

    private func requestSuggestion(_ t: SuggestionTrigger) {
        guard let suggester else { return }
        let firedAt = Date()
        let window = Double(config.transcriptWindowSeconds)
        Task { [weak self] in
            // The build runs when the call starts, not now: an auto call
            // queued behind a running one sees the transcript as it is then.
            await suggester.request(t, firedAt: firedAt) { [weak self] in
                guard let snap = await self?.snapshot() else {   // the app is going away
                    return PromptBuilder.build(trigger: t, contextPrompt: "", context: .empty, snippets: [],
                                               transcript: [], windowSeconds: window)
                }
                return await Self.makeRequest(t, snap)
            }
        }
    }

    /// What a suggestion request is built from, taken on the main actor.
    private struct Snapshot: Sendable {
        var utterances: [Utterance]
        var recent: [String]
        var context: ContextBundle
        var prompt: String
        var vault: String?
        var config: BrainAidConfig
    }

    private func snapshot() -> Snapshot {
        // A source switched off is left out entirely: no folder means its
        // notes are neither sent nor excluded from vault search.
        Snapshot(utterances: utterances, recent: turns.suffix(3).map(\.text),
                 context: useFolder ? context : .empty, prompt: contextPrompt,
                 vault: useVault ? vaultPath.map(BrainAidConfig.expand) : nil, config: config)
    }

    /// Runs on the generic executor: vault search blocks its thread.
    nonisolated private static func makeRequest(_ t: SuggestionTrigger, _ s: Snapshot) async -> SuggestionRequest {
        let window = Double(s.config.transcriptWindowSeconds)
        var question: String?
        if case .question(let q) = t { question = q }
        let terms = VaultSearch.queryTerms(question: question, recent: s.recent,
                                           window: PromptBuilder.transcriptText(s.utterances, windowSeconds: window))
        let contextSnippets = s.context.search(terms: terms, rgBinary: s.config.rgBinary)
        let snippets = s.vault.map {
            VaultSearch.search(terms: terms, vault: $0, excludeFolder: s.context.vaultSearchExclude,
                               rgBinary: s.config.rgBinary)
        } ?? []
        return PromptBuilder.build(trigger: t, contextPrompt: s.prompt, context: s.context,
                                   contextSnippets: contextSnippets, snippets: snippets,
                                   transcript: s.utterances, windowSeconds: window)
    }

    private func suggestionChanged(_ state: SuggestionState) {
        panel.apply(state)
        // `recordingFolder` is kept after `stopped` on purpose: a suggestion
        // for the last questions, arriving after Stop, still belongs to that
        // call's suggestions.md. A new `started` replaces it.
        guard case .ready(let s, let t, _, let firedAt) = state, let folder = recordingFolder else { return }
        let elapsed = recordingStartedAt.map { firedAt.timeIntervalSince($0) } ?? 0
        let entry = SuggestionLog.entry(trigger: t, suggestion: s, elapsed: elapsed)
        Task.detached { SuggestionLog.append(entry, folder: folder) }
    }

    /// Appends the call to the day's journal (see `SuggestionJournal`).
    private func journal(_ run: SuggestionRun) {
        let ctx = SuggestionJournal.Context(contextFolder: contextFolder, contextPrompt: contextPrompt,
                                            model: config.suggestionModel, recordingFolder: recordingFolder,
                                            recordingStartedAt: recordingStartedAt, sources: sources)
        let line = SuggestionJournal.line(run, ctx)
        Task.detached { SuggestionJournal.append(line, dir: SuggestionJournal.defaultDir, date: run.firedAt) }
    }

    /// Sources in use, as the journal names them.
    var sources: [String] {
        (useFolder && !contextFolder.isEmpty ? ["folder"] : []) + (useVault && vaultPath != nil ? ["vault"] : [])
    }

    func showJournal() {
        let dir = SuggestionJournal.defaultDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    /// A context note outside the vault opens in its default app; anything
    /// else opens in Obsidian.
    func openNote(_ path: String) {
        if !context.insideVault, let note = context.files.first(where: { $0.path == path }) {
            NSWorkspace.shared.open(note.fileURL)
            return
        }
        guard let vault = vaultPath,
              let url = ObsidianVaults.openURL(vaultPath: BrainAidConfig.expand(vault), notePath: path) else { return }
        NSWorkspace.shared.open(url)
    }

    /// Recording time of `date` ("12:34"), or the wall-clock time when
    /// there is no recording.
    func mark(_ date: Date) -> String {
        guard let start = recordingStartedAt else { return date.formatted(date: .omitted, time: .standard) }
        return Timeline.mark(date.timeIntervalSince(start))
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// The question trigger behind a lock: the transcriber feeds it from its
/// actor, the main-actor timer ticks it.
private final class LockedTrigger: @unchecked Sendable {
    private let lock = NSLock()
    private var trigger = QuestionTrigger()
    func observe(_ d: TextDelta, now: Date) { lock.withLock { trigger.observe(d, now: now) } }
    func tick(now: Date) -> String? { lock.withLock { trigger.tick(now: now) } }
    func reset() { lock.withLock { trigger.reset() } }
}
