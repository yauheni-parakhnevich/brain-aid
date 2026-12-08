import SwiftUI
import TeleprompterCore

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header.padding(8)
            if let err = model.lastError {
                Text(err).font(.caption).foregroundStyle(.red).padding(.horizontal, 8)
            }
            if let problem = model.transcriberProblem {
                Text(problem).font(.caption).foregroundStyle(.red).padding(.horizontal, 8)
            }
            if case .failed(let why) = model.wlk {
                Text(why).font(.caption).foregroundStyle(.orange).padding(.horizontal, 8)
            }
            if let problem = model.settingsProblem {
                Text(problem).font(.caption).foregroundStyle(.orange).padding(.horizontal, 8)
            }
            if let problem = model.hotkeyProblem {
                Text(problem).font(.caption).foregroundStyle(.orange).padding(.horizontal, 8)
            }
            Divider()
            HSplitView {
                transcript.frame(minWidth: 320)
                SuggestionCards(model: model)
            }
        }
        .frame(minWidth: 640, minHeight: 360)
        .sheet(isPresented: $model.showContextSheet) { ContextSheet(model: model) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(wlkColor).frame(width: 8, height: 8).help(wlkHelp)
            Text(model.recorder.statusText).font(.callout).lineLimit(1)
            Spacer()
            switch model.recorder.phase {
            case .recording:
                Button("Stop") { model.stopRecording() }.disabled(!model.recorder.canStop)
            case .idle, .transcribing:
                Button("Start") { model.startRecording(micOnly: false) }.disabled(!model.recorder.canStart)
                Button("Mic only") { model.startRecording(micOnly: true) }.disabled(!model.recorder.canStart)
            case .unavailable:
                EmptyView()
            }
            Button("Context…") { model.showContextSheet = true }
            Toggle("Follow", isOn: $model.follow).toggleStyle(.checkbox)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.turns) { turn in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(Timeline.mark(turn.time))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(turn.track.label)
                                .font(.caption.bold())
                                .foregroundStyle(turn.track == .you ? .blue : .green)
                                .frame(width: 48, alignment: .trailing)
                            Text(turn.text).textSelection(.enabled)
                        }
                        .id(turn.id)
                    }
                }
                .padding(8)
            }
            .onChange(of: model.turns.last?.text) {
                guard model.follow, let id = model.turns.last?.id else { return }
                proxy.scrollTo(id, anchor: .bottom)
            }
        }
    }

    private var wlkColor: Color {
        switch model.wlk { case .ready: .green; case .starting: .yellow; case .failed: .red }
    }

    private var wlkHelp: String {
        switch model.wlk {
        case .ready: "WhisperLiveKit ready"
        case .starting: "WhisperLiveKit starting"
        case .failed(let why): why
        }
    }
}
