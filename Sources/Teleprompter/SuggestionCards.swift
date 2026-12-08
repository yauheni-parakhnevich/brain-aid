import SwiftUI
import TeleprompterCore

struct SuggestionCards: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(header).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if model.panel.running != nil { ProgressView().controlSize(.small) }
                Button("Suggest") { model.suggestNow() }.help("Also: \(model.config.hotkey)")
            }
            if let why = model.panel.failure {
                Text(why).font(.caption).foregroundStyle(.red).lineLimit(3)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    card("Answers", items: current?.answers ?? [])
                    card("Ask", items: current?.questions ?? [])
                    facts
                }
            }
        }
        .padding(8)
        .frame(minWidth: 260)
    }

    private var current: Suggestion? { model.panel.shown?.suggestion }

    private var header: String {
        if let t = model.panel.running { return "Thinking… (\(t.label))" }
        if model.panel.failure != nil { return "Suggestion failed" }
        if let shown = model.panel.shown {
            return "\(shown.at.formatted(date: .omitted, time: .standard)) · \(shown.trigger.label)"
        }
        return model.contextFolder.isEmpty ? "No context — click Context…" : "Context: \(model.contextFolder)"
    }

    private func card(_ title: String, items: [String]) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    Text(item).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { model.copy(item) }
                        .help("Click to copy")
                }
                if items.isEmpty { Text("—").foregroundStyle(.tertiary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var facts: some View {
        GroupBox("Facts") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array((current?.facts ?? []).enumerated()), id: \.offset) { _, fact in
                    if let note = fact.note {
                        Button { model.openNote(note) } label: {
                            Text(fact.text).underline().frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain).help("Open \(note)")
                    } else {
                        Text(fact.text).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { model.copy(fact.text) }
                            .help("Click to copy")
                    }
                }
                if (current?.facts ?? []).isEmpty { Text("—").foregroundStyle(.tertiary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
