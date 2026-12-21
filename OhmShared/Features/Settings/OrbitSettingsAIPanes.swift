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
        var focusedProviderID: Binding<String?> = .constant(nil)
    #endif
    let onOpenDevices: () -> Void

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
        Form {
            #if os(macOS)
                if let ask = ohm?.intelligence?.ask {
                    OrbitProviderSettingsPane(
                        ask: ask,
                        deviceLink: ohm?.intelligence?.deviceLink,
                        focusedProviderID: focusedProviderID
                    )
                    permissionsSection(ask)
                    OrbitCommandLineSettings(failure: ohm?.commandLineFailure)
                } else {
                    Section("Providers") {
                        OrbitSettingsProgressRow("Starting Ohm intelligence…")
                    }
                }
            #else
                if let deviceLink = ohm?.intelligence?.deviceLink {
                    mobileAskSection(deviceLink)
                } else {
                    Section("Ask") {
                        OrbitSettingsProgressRow("Starting Ohm intelligence…")
                    }
                }
            #endif

            if let memory = ohm?.intelligence?.memory {
                memorySections(memory)
            }
        }
        .formStyle(.grouped)
        .task(id: memoryTaskKey) {
            await loadMemory(for: memoryTaskKey)
        }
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

    #if os(macOS)
        @ViewBuilder
        private func permissionsSection(_ ask: AskSessionStore) -> some View {
            Section {
                Picker("Agents May", selection: Binding(get: { ask.trust.dial }, set: { ask.trust.dial = $0 })) {
                    ForEach(TrustDialMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Toggle(
                    "Edit files and run commands in project folder",
                    isOn: Binding(get: { ask.grantsFullAccess }, set: { ask.grantsFullAccess = $0 })
                )
            } header: {
                Text("Permissions")
            } footer: {
                Text(ask.trust.dial.subtitle)
            }

            if !ask.trust.trustedSites.isEmpty {
                Section("Trusted Sites") {
                    ForEach(ask.trust.trustedSites, id: \.self) { site in
                        LabeledContent {
                            Button("Remove", systemImage: "minus.circle") { ask.trust.distrust(site) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .help("Remove")
                        } label: {
                            Text(verbatim: site)
                        }
                    }
                }
            }
        }
    #else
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
                            get: {
                                if let saved = UUID(uuidString: defaultMacIDRaw),
                                    deviceLink.pairedMacs.contains(where: { $0.id == saved })
                                {
                                    return saved
                                }
                                return deviceLink.pairedMacs.first?.id ?? UUID()
                            },
                            set: { defaultMacIDRaw = $0.uuidString }
                        )
                    ) {
                        ForEach(deviceLink.pairedMacs) { mac in
                            Text(mac.isReachable ? mac.name : "\(mac.name) (Offline)")
                                .tag(mac.id)
                        }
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
    #endif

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
                #if os(macOS)
                    LabeledContent("Notes", value: "\(summary.sharedNotes) shared · \(summary.spaceNotes) in space")
                    if let vaultURL = summary.vaultURL {
                        Button("Reveal in Finder", systemImage: "folder") {
                            OrbitSettingsPlatform.revealInFinder(vaultURL)
                        }
                    }
                #else
                    LabeledContent("Shared Notes", value: "\(summary.sharedNotes)")
                    LabeledContent("Space Notes", value: "\(summary.spaceNotes)")
                #endif
            }

            #if os(macOS)
                TextField("Filter", text: $memoryQuery, prompt: Text("Filter memory notes…"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            #else
                TextField("Filter memory notes…", text: $memoryQuery)
            #endif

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
                    #if os(iOS)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Forget", systemImage: "trash") {
                                pendingForgetNote = note
                            }
                            .tint(.red)
                        }
                    #endif
                }
            }
        }
    }
}
