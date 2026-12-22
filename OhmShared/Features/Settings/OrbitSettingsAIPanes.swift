import OhmCore
import SwiftUI

// MARK: - AI & Memory

struct OrbitAIMemorySettingsPane: View {
    private struct MemoryTaskKey: Equatable {
        let spaceID: UUID?
        let isPrivate: Bool
        let query: String
        let mutationGeneration: UInt64
    }

    // MARK: - Variables

    let browser: BrowserStore
    let ohm: OhmIntelligenceHost?
    #if os(macOS)
        @Binding var focusedProviderID: String?
        @State private var showsMemory = false
        @State private var showsTrustedSites = false
        @AppStorage("ohm.ask.notifies") private var notifies = true
    #else
        let onOpenDevices: () -> Void
    #endif

    @State private var memoryQuery = ""
    @State private var memoryNotes: [BrowserMemoryBlockRow] = []
    @State private var memoryMutationGeneration: UInt64 = 0
    @State private var pendingForgetNote: BrowserMemoryBlockRow?
    #if os(iOS)
        @AppStorage("ohm.ask.attachesPage") private var attachesPageByDefault = true
        @AppStorage("ohm.ask.defaultMac") private var defaultMacIDRaw = ""
        @AppStorage(OrbitGeneralSettingsPane.workingShelfKey) private var workingShelfEnabled = true
    #endif

    private var memoryTaskKey: MemoryTaskKey {
        MemoryTaskKey(
            spaceID: browser.selectedSpaceID,
            isPrivate: browser.isPrivateBrowsing,
            query: memoryQuery,
            mutationGeneration: memoryMutationGeneration
        )
    }

    // MARK: - Body

    var body: some View {
        content
            .task(id: memoryTaskKey) {
                await loadMemory(for: memoryTaskKey)
            }
    }

    #if os(macOS)
        @ViewBuilder
        private var content: some View {
            if let ask = ohm?.intelligence?.ask {
                VStack(spacing: 0) {
                    OrbitProviderSettingsPane(
                        ask: ask,
                        deviceLink: ohm?.intelligence?.deviceLink,
                        focusedProviderID: $focusedProviderID
                    )
                    OrbitSettingsForm {
                        permissionRows(ask)
                        if let memory = ohm?.intelligence?.memory { memoryRows(memory) }
                    }
                }
                .sheet(isPresented: $showsTrustedSites) { trustedSitesSheet(ask) }
                .sheet(isPresented: $showsMemory) {
                    if let memory = ohm?.intelligence?.memory { confirmingForget(memorySheet(memory)) }
                }
            } else {
                OrbitSettingsProgressRow("Starting Ohm intelligence…")
                    .padding(OrbitSettingsMetrics.margin)
                    .frame(maxWidth: .infinity)
            }
        }

        @ViewBuilder
        private func permissionRows(_ ask: AskSessionStore) -> some View {
            OrbitSettingsPopUp(
                "Agent permissions", selection: Binding(get: { ask.trust.dial }, set: { ask.trust.dial = $0 })
            ) {
                ForEach(TrustDialMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            OrbitSettingsCaption(Text(ask.trust.dial.subtitle))
            Toggle(
                "Edit files and run commands in project folder",
                isOn: Binding(get: { ask.grantsFullAccess }, set: { ask.grantsFullAccess = $0 })
            )
            Toggle("Notify me when a chat finishes or needs me", isOn: $notifies)
            if !ask.trust.trustedSites.isEmpty {
                OrbitSettingsRow("Trusted sites") {
                    Button("Manage Trusted Sites…") { showsTrustedSites = true }
                }
                .orbitSettingsGroup()
            }
            if let snapshot = ask.localSnapshot, let choice = snapshot.titleChoice {
                OrbitSettingsPopUp(
                    "Chat titles",
                    selection: Binding(
                        get: { choice },
                        set: { next in
                            Task { await ask.applyProviderSettings(.init(titleChoice: next), scope: .thisMac) }
                        })
                ) {
                    OrbitChatTitleOptions(choice: choice, snapshot: snapshot)
                }
                .orbitSettingsGroup()
                if let note = OrbitChatTitleOptions.note(for: choice, snapshot: snapshot) {
                    OrbitSettingsCaption(Text(verbatim: note))
                }
            }
        }

        private func trustedSitesSheet(_ ask: AskSessionStore) -> some View {
            OrbitSettingsSheet {
                List(ask.trust.trustedSites, id: \.self) { site in
                    HStack {
                        Text(verbatim: site)
                        Spacer()
                        Button("Remove") { ask.trust.distrust(site) }.buttonStyle(.link)
                    }
                }
                .orbitSettingsList(empty: ask.trust.trustedSites.isEmpty ? "No Trusted Sites" : nil)
            }
        }

        @ViewBuilder
        private func memoryRows(_ memory: MemorySessionStore) -> some View {
            OrbitSettingsRow("Memory") {
                Button("Manage Memory…") { showsMemory = true }
            }
            .orbitSettingsGroup()
            if let summary = memory.summary {
                OrbitSettingsCaption(memoryCaption(for: summary))
            }
        }

        private func memoryCaption(for summary: BrowserMemorySummary) -> Text {
            let notes = Text("\(summary.sharedNotes) shared · \(summary.spaceNotes) in space")
            guard !summary.proposals.isEmpty else { return notes }
            return Text("\(notes) · \(summary.proposals.count) to review")
        }

        private func memorySheet(_ memory: MemorySessionStore) -> some View {
            let proposals = memory.summary?.proposals ?? []
            return OrbitSettingsSheet {
                OrbitSettingsSearchField(text: $memoryQuery)
                OrbitSettingsCaption(failure: memory.failure.flatMap { $0.isEmpty ? nil : $0 })
                List {
                    if !proposals.isEmpty {
                        Section("Pending Review") {
                            ForEach(proposals) { proposal in
                                memoryRow(proposal.title, proposal.body) { proposalButtons(proposal, memory) }
                            }
                        }
                    }
                    ForEach(memoryNotes) { note in
                        memoryRow(note.title, note.excerpt) {
                            Button("Forget…") { pendingForgetNote = note }.buttonStyle(.link)
                        }
                    }
                }
                .orbitSettingsList(empty: proposals.isEmpty && memoryNotes.isEmpty ? "No Memory Notes" : nil)
            } actions: {
                if let vaultURL = memory.summary?.vaultURL {
                    Button("Show in Finder") { OrbitSettingsPlatform.revealInFinder(vaultURL) }
                }
            }
        }

        private func memoryRow(_ title: String, _ text: String, @ViewBuilder buttons: () -> some View) -> some View {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: title)
                    Text(verbatim: text).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                buttons()
            }
        }
    #else
        private var content: some View {
            confirmingForget(form)
        }

        private var form: some View {
            Form {
                if let deviceLink = ohm?.intelligence?.deviceLink {
                    mobileAskSection(deviceLink)
                } else {
                    Section("Ask") {
                        OrbitSettingsProgressRow("Starting Ohm intelligence…")
                    }
                }
                if let memory = ohm?.intelligence?.memory {
                    memorySections(memory)
                }
            }
            .formStyle(.grouped)
        }
    #endif

    /// Asks before forgetting a note, over whatever lists the notes.
    private func confirmingForget(_ notes: some View) -> some View {
        notes
            .confirmationDialog(
                "Forget Memory Note?",
                isPresented: .isPresent($pendingForgetNote),
                titleVisibility: .visible
            ) {
                if let note = pendingForgetNote {
                    Button("Forget", role: .destructive) {
                        pendingForgetNote = nil
                        guard let memory = ohm?.intelligence?.memory else { return }
                        runMemoryMutation(memory) { await memory.forget(blockID: note.id) }
                    }
                }
                Button("Cancel", role: .cancel) { pendingForgetNote = nil }
            } message: {
                if let note = pendingForgetNote {
                    Text("This permanently removes “\(note.title)” from your Memory Vault.")
                }
            }
    }

    @ViewBuilder
    private func proposalButtons(_ proposal: BrowserMemoryProposal, _ memory: MemorySessionStore) -> some View {
        Button("Approve") {
            runMemoryMutation(memory) {
                await memory.approveProposal(blockID: proposal.id, expectedDigest: proposal.digest)
            }
        }
        .buttonStyle(.borderless)
        Button("Reject", role: .destructive) {
            runMemoryMutation(memory) {
                await memory.rejectProposal(blockID: proposal.id, expectedDigest: proposal.digest)
            }
        }
        .buttonStyle(.borderless)
    }

    // MARK: - Actions - Data

    private func loadMemory(for key: MemoryTaskKey) async {
        guard let intel = ohm?.activate() else { return }
        let nextAccess = BrowserMemoryAccess(spaceID: key.spaceID, isPrivate: key.isPrivate)
        let accessChanged = intel.memory.access != nextAccess
        intel.memory.access = nextAccess
        if accessChanged {
            memoryNotes = []
        }
        await intel.memory.refresh()
        guard !Task.isCancelled, key == memoryTaskKey else { return }
        let results = await intel.memory.blocks(matching: key.query)
        guard !Task.isCancelled, key == memoryTaskKey else { return }
        memoryNotes = results
    }

    private func runMemoryMutation(_ memory: MemorySessionStore, _ action: @escaping @MainActor () async -> Void) {
        let expectedAccess = BrowserMemoryAccess(
            spaceID: browser.selectedSpaceID,
            isPrivate: browser.isPrivateBrowsing
        )
        Task {
            guard memory.access == expectedAccess else { return }
            await action()
            guard memory.access == expectedAccess, memory.failure == nil else { return }
            memoryMutationGeneration &+= 1
        }
    }

    // MARK: - Actions - Sections

    #if os(iOS)
        @ViewBuilder
        private func mobileAskSection(_ deviceLink: DeviceLinkSessionStore) -> some View {
            Section {
                Toggle("Attach Current Page by Default", isOn: $attachesPageByDefault)
                Toggle(isOn: $workingShelfEnabled) {
                    Text("Working section")
                    Text("Group background running threads into a collapsible Working section.")
                }

                if deviceLink.pairedMacs.isEmpty {
                    Button("Open Devices Settings", action: onOpenDevices)
                } else {
                    Picker(
                        "Default Mac",
                        selection: Binding(
                            get: { defaultMacID(deviceLink) ?? UUID() },
                            set: { defaultMacIDRaw = $0.uuidString }
                        )
                    ) {
                        ForEach(deviceLink.pairedMacs) { mac in
                            Text(mac.isReachable ? mac.name : "\(mac.name) (Offline)")
                                .tag(mac.id)
                        }
                    }
                    if let ask = ohm?.intelligence?.ask, let macID = defaultMacID(deviceLink) {
                        titlePicker(ask, on: macID)
                    }
                }
            } header: {
                Text("Ask via Linked Mac")
            } footer: {
                if deviceLink.pairedMacs.isEmpty {
                    Text(
                        "Pair a Mac in Settings → Devices to run Ask from this device. Ask runs on your paired Mac over Device Link and respects its agent and workspace permissions."
                    )
                } else {
                    Text(
                        "Ask runs on your paired Mac over Device Link and respects its agent and workspace permissions."
                    )
                }
            }
        }

        private func defaultMacID(_ deviceLink: DeviceLinkSessionStore) -> UUID? {
            let macs = deviceLink.pairedMacs.map(\.id)
            return UUID(uuidString: defaultMacIDRaw).flatMap { macs.contains($0) ? $0 : nil } ?? macs.first
        }

        /// Who names the chats Mac `macID` runs, which is that Mac's own setting.
        private func titlePicker(_ ask: AskSessionStore, on macID: UUID) -> some View {
            let snapshot = ask.settingsSnapshot(for: macID)
            let choice = snapshot?.titleChoice
            return Picker(
                selection: Binding(
                    get: { choice ?? .automatic },
                    set: { next in
                        Task { await ask.applyProviderSettings(.init(titleChoice: next), scope: .linkedMac(macID)) }
                    })
            ) {
                OrbitChatTitleOptions(choice: choice ?? .automatic, snapshot: snapshot)
            } label: {
                Text("Chat Titles")
                if let note = OrbitChatTitleOptions.note(for: choice ?? .automatic, snapshot: snapshot) {
                    Text(verbatim: note)
                }
            }
            .disabled(choice == nil || ask.silentRemoteHosts.contains(macID))
            .task(id: macID) { await ask.refreshRemoteProviders(for: macID) }
        }

        @ViewBuilder
        private func memorySections(_ memory: MemorySessionStore) -> some View {
            let proposals = memory.summary?.proposals ?? []

            if !proposals.isEmpty {
                Section("Pending Review") {
                    ForEach(proposals) { proposal in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(proposal.title)
                                    .fontWeight(.medium)
                                Text(proposal.body)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            proposalButtons(proposal, memory)
                        }
                    }
                }
            }

            Section("Memory Vault") {
                if let failure = memory.failure, !failure.isEmpty {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if let summary = memory.summary {
                    LabeledContent("Shared Notes", value: "\(summary.sharedNotes)")
                    LabeledContent("Space Notes", value: "\(summary.spaceNotes)")
                }

                TextField("Filter memory notes…", text: $memoryQuery)

                if memoryNotes.isEmpty {
                    Text("No saved memory notes")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(memoryNotes.prefix(30)) { note in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(note.title)
                                    .fontWeight(.medium)
                                Text(note.excerpt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button("Forget", role: .destructive) {
                                pendingForgetNote = note
                            }
                            .buttonStyle(.borderless)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Forget", systemImage: "trash") {
                                pendingForgetNote = note
                            }
                            .tint(.red)
                        }
                    }
                }
            }
        }
    #endif
}

// MARK: - Chat Titles

/// Who may name the chats a Mac runs: the model Automatic picks now, one the person picks, or nobody.
struct OrbitChatTitleOptions: View {
    // MARK: - Variables

    let choice: ChatTitleChoice
    let snapshot: RemoteProviderSettingsSnapshot?

    private var models: [ChatTitleModel] { snapshot?.titleModels ?? [] }

    /// The model that names chats with the Mac's default provider.
    private var automatic: ChatTitleModel? {
        snapshot.flatMap { ChatTitleChoice.automatic.candidates(from: models, for: Self.defaultProviderID($0)).first }
    }

    private var providers: [(id: String, title: String)] {
        models.reduce(into: []) { found, model in
            if !found.contains(where: { $0.id == model.providerID }) {
                found.append((model.providerID, model.providerTitle))
            }
        }
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let automatic {
                Text("Automatic (\(automatic.title))")
            } else {
                Text("Automatic")
            }
        }
        .tag(ChatTitleChoice.automatic)
        ForEach(providers, id: \.id) { provider in
            Section(provider.title) {
                ForEach(models.filter { $0.providerID == provider.id }) { model in
                    Text(verbatim: model.title)
                        .tag(ChatTitleChoice.model(providerID: model.providerID, modelID: model.modelID))
                }
            }
        }
        if case .model(_, let modelID) = choice, !models.contains(where: { $0.id == choice.rawValue }) {
            Text(verbatim: modelID).tag(choice)
        }
        Divider()
        Text("Off").tag(ChatTitleChoice.off)
    }

    // MARK: - Actions

    /// What Automatic does for chats with the Mac's other providers, above all when it would send the start of one
    /// to a company that chat doesn't use, or nil when there is nothing to add.
    static func note(for choice: ChatTitleChoice, snapshot: RemoteProviderSettingsSnapshot?) -> String? {
        guard choice == .automatic, let snapshot else { return nil }
        let models = snapshot.titleModels ?? []
        let notes = snapshot.providers.filter(\.isReadyToRun).compactMap { provider -> String? in
            guard let pick = choice.candidates(from: models, for: provider.id).first else { return nil }
            if pick.providerID != provider.id {
                return String(
                    localized: "\(provider.title) lists no small model, so \(pick.providerTitle) names its chats.")
            }
            guard provider.id != defaultProviderID(snapshot) else { return nil }
            return String(localized: "\(provider.title) chats use \(pick.title).")
        }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    private static func defaultProviderID(_ snapshot: RemoteProviderSettingsSnapshot) -> String? {
        let ready = snapshot.providers.filter(\.isReadyToRun)
        return (ready.first { $0.id == snapshot.defaultProviderID } ?? ready.first)?.id
    }
}
