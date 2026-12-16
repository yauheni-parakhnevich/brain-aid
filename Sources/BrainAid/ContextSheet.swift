import AppKit
import SwiftUI
import BrainAidCore

struct ContextSheet: View {
    @ObservedObject var model: AppModel
    @State private var vaults: [ObsidianVault] = []
    @State private var vault = ""                 // "" = no vault
    @State private var folder = ""
    @State private var prompt = ""
    @State private var useFolder = true
    @State private var useVault = true
    @State private var note: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Conversation context").font(.headline)
            Picker("Vault", selection: $vault) {
                Text("None").tag("")
                ForEach(vaults, id: \.path) { Text($0.name).tag($0.path) }
            }
            HStack {
                TextField("Folder (vault-relative, or an absolute path)", text: $folder)
                Button("Choose…") { chooseFolder() }
                Button("Clear") { folder = ""; prompt = ""; note = nil }
                    .disabled(folder.isEmpty && prompt.isEmpty)
                    .help("No context folder: Apply to use only the vault")
            }
            if let note { Text(note).font(.caption).foregroundStyle(.orange) }
            HStack(spacing: 16) {
                Text("Use:").font(.caption)
                Toggle("Context folder", isOn: $useFolder).toggleStyle(.checkbox).disabled(folder.isEmpty)
                Toggle("Vault search", isOn: $useVault).toggleStyle(.checkbox).disabled(vault.isEmpty)
            }
            .help("Which notes suggestions draw on during the call")
            Text("Prompt — what you want from this conversation").font(.caption)
            TextEditor(text: $prompt).font(.body).frame(minHeight: 80, idealHeight: 120, maxHeight: 200).border(.separator)
            if !model.recents.isEmpty {
                Text("Recent").font(.caption)
                // By position: a hand-edited config.json may repeat a folder.
                ForEach(Array(model.recents.enumerated()), id: \.offset) { _, r in
                    HStack(spacing: 6) {
                        Button(r.folder) {
                            folder = r.folder; prompt = r.prompt; useFolder = r.useFolder; useVault = r.useVault; note = nil
                        }
                        .buttonStyle(.link)
                        Button { model.forgetRecent(r.folder) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove from Recent")
                    }
                }
            }
            if model.context.searched {
                Text("Larger than \(model.config.contextCapBytes / 1000) KB: searched for each question instead of sent whole.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if model.loadingContext {
                    ProgressView().controlSize(.small)
                } else {
                    Text("\(model.context.files.count) notes, \(model.context.totalBytes / 1000) KB").font(.caption)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Apply") {
                    model.applyContext(vault: vault.isEmpty ? nil : vault,
                                       folder: folder.trimmingCharacters(in: .whitespacesAndNewlines), prompt: prompt,
                                       useFolder: useFolder, useVault: useVault)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 460)
        .onAppear {
            vaults = ObsidianVaults.load()
            vault = model.vaultPath ?? ""
            // The configured vault may be spelled differently ("~/…", a
            // trailing "/"): select Obsidian's entry rather than add a twin.
            // A vault Obsidian doesn't list still needs a picker entry.
            if !vault.isEmpty, let same = vaults.first(where: { Self.samePath($0.path, vault) }) {
                vault = same.path
            } else if !vault.isEmpty {
                vaults.insert(ObsidianVault(name: (vault as NSString).lastPathComponent, path: vault), at: 0)
            }
            folder = model.contextFolder
            prompt = model.contextPrompt
            useFolder = model.useFolder
            useVault = model.useVault
        }
    }

    private static func normalised(_ path: String) -> String {
        var p = BrainAidConfig.expand(path)
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }

    private static func samePath(_ a: String, _ b: String) -> Bool { normalised(a) == normalised(b) }

    /// Any folder: inside the vault it is stored vault-relative, elsewhere
    /// absolute. The vault root itself is refused — it is searched anyway.
    private func chooseFolder() {
        let v = vault.isEmpty ? nil : vault
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: BrainAidConfig.expand(v ?? "~"), isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let stored = ContextStore.storedFolder(url, vaultPath: v)
        if stored.isEmpty {
            note = "That is the whole vault, which suggestions search anyway: pick a folder inside it."
            return
        }
        note = nil
        folder = stored
        let promptFile = url.appendingPathComponent(ContextStore.promptFile)
        if prompt.isEmpty, let text = try? String(contentsOf: promptFile, encoding: .utf8) {
            prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
