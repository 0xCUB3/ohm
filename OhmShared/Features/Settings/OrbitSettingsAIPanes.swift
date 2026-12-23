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

    /// Which of a chat's news macOS tells the person.
    private enum ChatNews {
        case all, needed, none
    }

    // MARK: - Variables

    let browser: BrowserStore
    let ohm: OhmIntelligenceHost?
    #if os(macOS)
        @Binding var focusedProviderID: String?
        @State private var showsMemory = false
        @State private var showsTrustedSites = false
        @State private var paysWithoutAsking = OhmAskPayments.areAllowed
        @State private var confirmsPayments = false
        @AppStorage("ohm.ask.notifies") private var notifies = true
        @AppStorage("ohm.ask.notifiesOnlyWhenNeeded") private var notifiesOnlyWhenNeeded = false
        @State private var chosenScope = ProviderSettingsScope.thisMac
    #else
        let onOpenDevices: () -> Void
    #endif

    @State private var memoryQuery = ""
    @State private var memoryNotes: [BrowserMemoryBlockRow] = []
    @State private var memoryMutationGeneration: UInt64 = 0
    @State private var pendingForgetNote: BrowserMemoryBlockRow?
    /// Which Macs kept their settings after the last change, if any did.
    @State private var scopeWarning: String?
    @State private var isMatching = false
    #if os(iOS)
        @State private var chosenScope: ProviderSettingsScope?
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
                let macs = macScope(ask)
                VStack(spacing: 0) {
                    if !macs.macs.isEmpty { scopeRows(macs) }
                    OrbitProviderSettingsPane(
                        ask: ask, settingsScope: macs.scope, focusedProviderID: $focusedProviderID
                    ) {
                        permissionRows(macs)
                        chatRows(macs)
                    }
                    .id(macs.scope)
                }
                .onChange(of: macs.scope) { scopeWarning = nil }
                .onChange(of: focusedProviderID) { _, id in if id != nil { chosenScope = .thisMac } }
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

        private func macScope(_ ask: AskSessionStore) -> OrbitAskMacScope {
            let macs = ohm?.intelligence?.deviceLink.pairedMacs ?? []
            let isValid =
                switch chosenScope {
                case .thisMac: true
                case .linkedMac(let id): macs.contains { $0.id == id }
                case .allMacs: !macs.isEmpty
                }
            return OrbitAskMacScope(ask: ask, macs: macs, scope: isValid ? chosenScope : .thisMac, baseID: nil)
        }

        /// The one control for whose settings the whole pane shows and changes.
        private func scopeRows(_ macs: OrbitAskMacScope) -> some View {
            Form {
                OrbitSettingsPopUp("Settings for", selection: Binding(get: { macs.scope }, set: { chosenScope = $0 })) {
                    Text("This Mac").tag(ProviderSettingsScope.thisMac)
                    ForEach(macs.macs) { mac in
                        Text(mac.isReachable ? mac.name : "\(mac.name) (Offline)")
                            .tag(ProviderSettingsScope.linkedMac(mac.id))
                    }
                    Divider()
                    Text("All Macs").tag(ProviderSettingsScope.allMacs)
                }
                ForEach(macs.notes, id: \.self) { OrbitSettingsCaption(Text(verbatim: $0)) }
                OrbitSettingsCaption(failure: scopeWarning)
                if macs.canMatch {
                    Button("Make All Match This Mac") { match(macs) }.disabled(isMatching)
                }
            }
            .formStyle(.columns)
            .fixedSize()
            .padding(.top, OrbitSettingsMetrics.margin)
        }

        private var chatNews: Binding<ChatNews> {
            Binding {
                notifies ? notifiesOnlyWhenNeeded ? .needed : .all : .none
            } set: { news in
                notifies = news != .none
                notifiesOnlyWhenNeeded = news == .needed
            }
        }

        /// What agents may do. Payments without asking belong to this Mac alone: `OhmAskPayments` keeps them out of
        /// every sync, and only the person's own yes here turns them on.
        @ViewBuilder
        private func permissionRows(_ macs: OrbitAskMacScope) -> some View {
            if let permissions = macs.snapshot?.permissions {
                OrbitSettingsPictures(
                    title: "Agent permissions", choices: TrustDialMode.allCases,
                    selection: Binding(get: { permissions.dial }, set: { send(.init(trustDial: $0), to: macs) })
                ) {
                    $0.title
                } picture: {
                    page(under: $0)
                }
                OrbitSettingsCaption(Text(permissions.dial.subtitle))
                if permissions.dial == .handsFree {
                    OrbitSettingsCaption(
                        Text(
                            "After one check with Touch ID or your password, Ask signs in with the passwords, codes and passkeys saved in Ohm, on the websites they belong to, until you choose another mode. Logins you set to Never or Ask keep that."
                        )
                    )
                    .padding(.top, 4)
                }
                Toggle(
                    "Edit files and run commands in project folder",
                    isOn: Binding(get: { permissions.editsFiles }, set: { send(.init(editsFiles: $0), to: macs) })
                )
                .padding(.top, 4)
            }
            if macs.scope == .thisMac {
                Toggle(
                    "Allow payments without asking",
                    isOn: Binding(
                        get: { paysWithoutAsking },
                        set: { wanted in
                            confirmsPayments = wanted
                            if !wanted { OhmAskPayments.allow(false) }
                            paysWithoutAsking = OhmAskPayments.areAllowed
                        })
                )
                .accessibilityIdentifier("orbit-ask-payments-without-asking")
                .alert("Let Ask spend money without asking?", isPresented: $confirmsPayments) {
                    Button("Cancel", role: .cancel) {}
                        .keyboardShortcut(.defaultAction)
                    Button("Allow Payments", role: .destructive) {
                        OhmAskPayments.allow(true)
                        paysWithoutAsking = OhmAskPayments.areAllowed
                    }
                } message: {
                    Text(
                        "Ask will be able to spend real money with the cards and accounts you’re signed in to. A page can mislead it into buying something you don’t want, and purchases may not be refundable."
                    )
                }
                OrbitSettingsCaption(
                    Text(
                        macs.ask.trust.dial == .handsFree
                            ? "For this Mac only. Each payment made this way is noted in its chat."
                            : "For this Mac only, and only with Full Access."),
                    underCheckbox: true)
            }
        }

        /// A page an agent only reads, one where it asks first, and one where it presses the button itself.
        private func page(under mode: TrustDialMode) -> some View {
            VStack(alignment: .leading, spacing: 5) {
                OrbitSettingsPictureBar(isAccent: mode == .look)
                OrbitSettingsPictureBar(isAccent: mode == .look, width: 44)
                OrbitSettingsPictureBar(width: 52)
                OrbitSettingsPictureBar(width: 36)
            }
            .padding(7)
            .overlay {
                switch mode {
                case .look: EmptyView()
                case .ask:
                    VStack(spacing: 5) {
                        OrbitSettingsPictureBar(width: 26, height: 4)
                        HStack(spacing: 3) {
                            OrbitSettingsPictureBar(width: 14, height: 7)
                            OrbitSettingsPictureBar(isAccent: true, width: 14, height: 7)
                        }
                    }
                    .padding(6)
                    .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
                case .handsFree:
                    OrbitSettingsPictureBar(isAccent: true, width: 34, height: 13)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "cursorarrow").font(.system(size: 13, weight: .semibold))
                                .offset(x: 3, y: 9)
                        }
                }
            }
        }

        @ViewBuilder
        private func chatRows(_ macs: OrbitAskMacScope) -> some View {
            if macs.scope == .thisMac {
                OrbitSettingsPopUp("Notify me", selection: chatNews) {
                    Text("When a chat finishes or needs me").tag(ChatNews.all)
                    Text("Only when a chat needs me").tag(ChatNews.needed)
                    Text("Never").tag(ChatNews.none)
                }
                .orbitSettingsGroup()
            }
            if let snapshot = macs.snapshot, let choice = snapshot.titleChoice {
                OrbitSettingsPopUp(
                    "Chat titles",
                    selection: Binding(get: { choice }, set: { send(.init(titleChoice: $0), to: macs) })
                ) {
                    OrbitChatTitleOptions(choice: choice, snapshot: snapshot)
                }
                if let note = OrbitChatTitleOptions.note(for: choice, snapshot: snapshot) {
                    OrbitSettingsCaption(Text(verbatim: note))
                }
            }
            if macs.scope == .thisMac {
                AskChatSwipeSettings()
                if let memory = ohm?.intelligence?.memory {
                    OrbitSettingsRow("Memory") {
                        Button("Manage Memory…") { showsMemory = true }
                    }
                    .orbitSettingsGroup()
                    if let waiting = memory.summary?.proposals.count, waiting > 0 {
                        OrbitSettingsCaption(Text("\(waiting) to review"))
                    }
                }
                if !macs.ask.trust.trustedSites.isEmpty {
                    OrbitSettingsRow("Trusted sites") {
                        Button("Manage Trusted Sites…") { showsTrustedSites = true }
                    }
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

        private func memorySheet(_ memory: MemorySessionStore) -> some View {
            let proposals = memory.summary?.proposals ?? []
            return OrbitSettingsSheet {
                OrbitSettingsSearchField(text: $memoryQuery)
                OrbitSettingsCaption(failure: memory.failure.flatMap { $0.isEmpty ? nil : $0 })
                List {
                    if !proposals.isEmpty {
                        Section("Pending Review") {
                            ForEach(proposals) { proposal in
                                memoryRow(proposal.title, proposal.body, warning: proposal.warning) {
                                    proposalButtons(proposal, memory)
                                }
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
                if let summary = memory.summary {
                    OrbitSettingsCaption(Text("\(summary.sharedNotes) shared · \(summary.spaceNotes) in space"))
                }
            }
        }

        private func memoryRow(
            _ title: String, _ text: String, warning: String? = nil, @ViewBuilder buttons: () -> some View
        ) -> some View {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: title)
                    // One that needs a second look is there to read whole.
                    Text(verbatim: text).font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(warning == nil ? 2 : nil)
                    memoryWarning(warning)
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
                    AskChatSwipeSettings()
                    if let ask = ohm?.intelligence?.ask, let macID = defaultMacID(deviceLink) {
                        mobileMacSections(macScope(ask, deviceLink, defaultMacID: macID))
                    }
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
    private func memoryWarning(_ warning: String?) -> some View {
        if let warning {
            Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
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

    // MARK: - Actions - Scope

    private func send(_ patch: RemoteProviderSettingsPatch, to macs: OrbitAskMacScope) {
        Task { scopeWarning = await macs.send(patch) }
    }

    private func match(_ macs: OrbitAskMacScope) {
        isMatching = true
        Task {
            scopeWarning = await macs.matchAll()
            isMatching = false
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

    #if os(iOS)
        @ViewBuilder
        private func mobileAskSection(_ deviceLink: DeviceLinkSessionStore) -> some View {
            Section {
                Toggle("Attach Current Page by Default", isOn: $attachesPageByDefault)
                Toggle(isOn: $workingShelfEnabled) {
                    Text("Working section")
                    Text("Group chats running in the background into a collapsible Working section.")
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

        private func macScope(
            _ ask: AskSessionStore, _ deviceLink: DeviceLinkSessionStore, defaultMacID: UUID
        ) -> OrbitAskMacScope {
            let macs = deviceLink.pairedMacs
            var scope = chosenScope ?? .linkedMac(defaultMacID)
            if case .linkedMac(let id) = scope, !macs.contains(where: { $0.id == id }) {
                scope = .linkedMac(defaultMacID)
            }
            return OrbitAskMacScope(ask: ask, macs: macs, scope: scope, baseID: defaultMacID)
        }

        /// The settings a linked Mac keeps for the chats it runs, for that Mac or all of them.
        @ViewBuilder
        private func mobileMacSections(_ macs: OrbitAskMacScope) -> some View {
            Section {
                Picker("Settings For", selection: Binding(get: { macs.scope }, set: { chosenScope = $0 })) {
                    ForEach(macs.macs) { mac in
                        Text(mac.isReachable ? mac.name : "\(mac.name) (Offline)")
                            .tag(ProviderSettingsScope.linkedMac(mac.id))
                    }
                    if macs.macs.count > 1 { Text("All Macs").tag(ProviderSettingsScope.allMacs) }
                }
                if macs.canMatch, let base = macs.macs.first(where: { $0.id == macs.baseID }) {
                    Button("Make All Match \(base.name)") { match(macs) }.disabled(isMatching)
                }
            } footer: {
                Text(verbatim: (macs.notes + [scopeWarning].compactMap(\.self)).joined(separator: "\n"))
            }
            .task(id: macs.scope) {
                scopeWarning = nil
                macs.ask.refreshHosts()
            }
            if let snapshot = macs.snapshot {
                mobileProviderSection(snapshot, macs).disabled(isSilent(macs))
                mobilePermissionSection(snapshot, macs).disabled(isSilent(macs))
            }
        }

        /// Whether the one Mac on screen can't take a change now.
        private func isSilent(_ macs: OrbitAskMacScope) -> Bool {
            guard case .linkedMac(let id) = macs.scope else { return false }
            return macs.ask.silence(of: id) != nil
        }

        private func mobileProviderSection(
            _ snapshot: RemoteProviderSettingsSnapshot, _ macs: OrbitAskMacScope
        ) -> some View {
            Section("Providers") {
                ForEach(snapshot.providers.filter(\.isInstalled)) { provider in
                    Toggle(
                        isOn: Binding(
                            get: { provider.isEnabled },
                            set: { send(.init(providerID: provider.id, isEnabled: $0), to: macs) })
                    ) {
                        Label {
                            Text(verbatim: provider.title)
                        } icon: {
                            OrbitProviderIcon(
                                providerID: provider.baseKindID, fallbackSymbol: provider.symbol, size: 20)
                        }
                    }
                    if provider.isEnabled, let model = provider.startingModel {
                        Picker(
                            "Default Model",
                            selection: Binding(
                                get: { model.id },
                                set: { id in
                                    let effort = provider.models.first { $0.id == id }?.defaultEffortID
                                    send(
                                        .init(providerID: provider.id, defaultModelID: id, defaultEffortID: effort),
                                        to: macs)
                                })
                        ) {
                            ForEach(provider.models) { Text(verbatim: $0.title).tag($0.id) }
                        }
                        if model.efforts.count > 1 {
                            Picker(
                                "Effort",
                                selection: Binding(
                                    get: { provider.defaultEffortID ?? model.defaultEffortID ?? "" },
                                    set: { send(.init(providerID: provider.id, defaultEffortID: $0), to: macs) })
                            ) {
                                ForEach(model.efforts) { Text(verbatim: $0.title).tag($0.id) }
                            }
                        }
                    }
                }
            }
        }

        private func mobilePermissionSection(
            _ snapshot: RemoteProviderSettingsSnapshot, _ macs: OrbitAskMacScope
        ) -> some View {
            Section {
                if let permissions = snapshot.permissions {
                    Picker(
                        "Agent Permissions",
                        selection: Binding(get: { permissions.dial }, set: { send(.init(trustDial: $0), to: macs) })
                    ) {
                        ForEach(TrustDialMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Toggle(
                        "Edit Files and Run Commands",
                        isOn: Binding(get: { permissions.editsFiles }, set: { send(.init(editsFiles: $0), to: macs) }))
                }
                if let choice = snapshot.titleChoice {
                    Picker(
                        selection: Binding(get: { choice }, set: { send(.init(titleChoice: $0), to: macs) })
                    ) {
                        OrbitChatTitleOptions(choice: choice, snapshot: snapshot)
                    } label: {
                        Text("Chat Titles")
                        if let note = OrbitChatTitleOptions.note(for: choice, snapshot: snapshot) {
                            Text(verbatim: note)
                        }
                    }
                }
            } footer: {
                if snapshot.permissions != nil {
                    Text("Letting agents do more asks for a yes on the Mac itself.")
                }
            }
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
                                memoryWarning(proposal.warning)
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
