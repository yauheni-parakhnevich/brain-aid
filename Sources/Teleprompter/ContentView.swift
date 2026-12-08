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
            if case .failed(let why) = model.wlk {
                Text(why).font(.caption).foregroundStyle(.orange).padding(.horizontal, 8)
            }
            Divider()
            transcript
        }
        .frame(minWidth: 380, minHeight: 300)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(wlkColor).frame(width: 8, height: 8).help(wlkHelp)
            Text(statusText).font(.callout).lineLimit(1)
            Spacer()
            switch model.recorder {
            case .recording:
                Button("Stop") { model.stopRecording() }
            case .idle:
                Button("Start") { model.startRecording(micOnly: false) }.disabled(model.stopping)
                Button("Mic only") { model.startRecording(micOnly: true) }.disabled(model.stopping)
            case .unavailable:
                EmptyView()
            }
            Toggle("Follow", isOn: $model.follow).toggleStyle(.checkbox)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.turns) { turn in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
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

    private var statusText: String {
        switch model.recorder {
        case .unavailable: "hearingaid not running"
        case .idle: model.stopping ? "transcribing last call…" : "idle"
        case .recording(_, let micOnly): micOnly ? "recording (mic only)" : "recording"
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
