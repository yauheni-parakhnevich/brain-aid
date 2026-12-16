import SwiftUI
import BrainAidCore

/// The suggestion feed: one card per suggestion, newest on top.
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
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(model.panel.entries) { entry in
                            card(entry).id(entry.id)
                        }
                        if model.panel.entries.isEmpty {
                            Text("No suggestions yet").foregroundStyle(.tertiary)
                        }
                    }
                }
                .onChange(of: model.panel.shown?.id) {
                    guard model.follow, let id = model.panel.shown?.id else { return }
                    proxy.scrollTo(id, anchor: .top)
                }
            }
        }
        .padding(8)
        .frame(minWidth: 260)
    }

    private var header: String {
        if let t = model.panel.running { return "Thinking… (\(t.label))" }
        if model.panel.failure != nil { return "Suggestion failed" }
        let sources = model.sources
        if sources.isEmpty { return "No notes in use — click Context…" }
        var parts: [String] = []
        if sources.contains("folder") { parts.append(model.contextFolder) }
        if sources.contains("vault") { parts.append("vault") }
        return "Context: " + parts.joined(separator: " + ")
    }

    private func card(_ entry: SuggestionPanel.Shown) -> some View {
        let s = entry.suggestion
        return GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(model.mark(entry.firedAt)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(entry.trigger.label).font(.caption.bold()).textSelection(.enabled)
                }
                if !s.questions.isEmpty {
                    Text("Ask").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array((s.answers + s.questions).enumerated()), id: \.offset) { _, item in
                    Text(item).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { model.copy(item) }
                        .help("Click to copy")
                }
                if s.answers.isEmpty && s.questions.isEmpty {
                    Text("—").foregroundStyle(.tertiary)
                }
                ForEach(Array(s.facts.enumerated()), id: \.offset) { _, item in
                    factRow(item)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func factRow(_ fact: Fact) -> some View {
        if let note = fact.note {
            Button { model.openNote(note) } label: {
                Text(fact.text).underline().font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain).help("Open \(note)")
        } else {
            Text(fact.text).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { model.copy(fact.text) }
                .help("Click to copy")
        }
    }
}
