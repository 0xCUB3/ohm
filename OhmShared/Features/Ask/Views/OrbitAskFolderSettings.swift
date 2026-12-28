import OhmCore
import SwiftUI

/// What the chats of one folder have of their own: its name and icon, the agent they start with and how far it goes. The
/// folder's Mac keeps it. Rules for agents are the folder's own files.
struct OrbitAskFolderSettings: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let folder: AskFolder
    /// Opens a file of the folder, where this device has it.
    var openFile: ((URL) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var settings: ChatFolderSettings
    @State private var showsModels = false
    @State private var isSaving = false
    @State private var failure: String?

    private var entry: ChatFolder { ask.entry(of: folder) }
    private var host: BrowserAskHost? { ask.hosts.first { $0.id == folder.hostID } }
    private var provider: BrowserAskProvider? { ask.provider(settings.providerID, for: folder.hostID) }
    private var model: BrowserAskModel? { provider?.models.first { $0.id == settings.modelID } }

    // MARK: - Initializers

    init(_ folder: AskFolder, ask: AskSessionStore, openFile: ((URL) -> Void)? = nil) {
        self.folder = folder
        self.ask = ask
        self.openFile = openFile
        _settings = State(initialValue: ask.entry(of: folder).settings)
    }

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 0) {
                Text("Folder Settings").font(.headline).padding([.top, .horizontal], 20)
                form
            }
            .frame(width: 460)
            .fixedSize(horizontal: false, vertical: true)
        #else
            NavigationStack { form.navigationTitle("Folder Settings").navigationBarTitleDisplayMode(.inline) }
        #endif
    }

    private var form: some View {
        Form {
            Section {
                LabeledContent {
                    TextField(
                        "Name",
                        text: Binding(get: { settings.name ?? "" }, set: { settings.name = $0.isEmpty ? nil : $0 }),
                        prompt: Text(verbatim: folder.name)
                    )
                    .labelsHidden()
                } label: {
                    OrbitAskFolderIcon(
                        entry: ChatFolder(path: entry.path, icon: entry.icon, settings: settings), size: 22)
                }
                OrbitSymbolGrid(
                    selection: Binding(get: { settings.symbol ?? "" }, set: { settings.symbol = $0 }))
                if settings.symbol != nil {
                    Button(entry.icon == nil ? "Use a Folder Icon" : "Use the Folder’s Own Icon") {
                        settings.symbol = nil
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        verbatim: [AskFolder.short(entry.path), ask.hosts.count > 1 ? host?.name : nil]
                            .compactMap(\.self).joined(separator: " · "))
                    if let failure { Text(verbatim: failure).foregroundStyle(OhmStatusTone.danger.color) }
                }
            }
            Section("New Chats") {
                LabeledContent("Agent") {
                    Button(model?.title ?? provider?.title ?? String(localized: "Same as Other Chats")) {
                        showsModels = true
                    }
                    .ohmPopover(isPresented: $showsModels, arrowEdge: .bottom) { modelPicker }
                    if settings.providerID != nil {
                        Button("Same as Other Chats", systemImage: "xmark.circle.fill") {
                            (settings.providerID, settings.modelID, settings.effortID) = (nil, nil, nil)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                }
                if let model, model.efforts.count > 1 {
                    Picker("Effort", selection: $settings.effortID) {
                        ForEach(model.efforts) { effort in
                            Label(effort.title, systemImage: effort.gauge(in: model.efforts)).tag(Optional(effort.id))
                        }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
            Section {
                Picker("Permissions", selection: $settings.dial) {
                    Text("Same as Other Chats").tag(TrustDialMode?.none)
                    ForEach(TrustDialMode.allCases, id: \.self) { Text(verbatim: $0.title).tag(Optional($0)) }
                }
            } footer: {
                if let dial = settings.dial { Text(verbatim: dial.subtitle) }
            }
            Section {
                if entry.rules.isEmpty {
                    Text("No AGENTS.md or CLAUDE.md").foregroundStyle(.secondary)
                }
                ForEach(entry.rules, id: \.self) { name in
                    LabeledContent(name) {
                        if let openFile, folder.hostID == nil {
                            Button("Open") {
                                dismiss()
                                openFile(URL(filePath: entry.path).appending(path: name))
                            }
                        }
                    }
                }
            } header: {
                Text("Rules for Agents")
            } footer: {
                Text("Claude follows CLAUDE.md, and most other agents AGENTS.md.")
            }
            Section {
                Button("Remove from List", role: .destructive) {
                    settings.isRemoved = true
                    save()
                }
            } footer: {
                Text("Its chats stay, under No Folder. Nothing on the disk changes.")
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(isSaving) }
        }
    }

    // MARK: - Actions

    private var modelPicker: some View {
        OrbitAskModelPicker(
            providers: ask.providers(for: folder.hostID), selectedProviderID: settings.providerID,
            selectedModelID: settings.modelID,
            onSelect: { provider, model in
                (settings.providerID, settings.modelID, settings.effortID) = (
                    provider.id, model.id, ask.effort(for: model, of: provider.id, on: folder.hostID)
                )
            },
            onDismiss: { showsModels = false }
        )
    }

    private func save() {
        isSaving = true
        let name = settings.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        settings.name = name.isEmpty ? nil : name
        Task {
            if await ask.change(settings, of: folder) { return dismiss() }
            isSaving = false
            settings.isRemoved = entry.settings.isRemoved
            let target = host?.name ?? String(localized: "The host Mac")
            failure = String(
                localized: "\(target) couldn’t save this. Check that it’s online and has the latest Ohm.")
        }
    }
}
