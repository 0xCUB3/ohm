import OhmCore
import OhmMemory
import SwiftUI

#if os(macOS)
    import AudioToolbox
    import OhmAgentRuntime
    import UniformTypeIdentifiers
#endif

// MARK: - AI & Memory

struct OrbitAIMemorySettingsPane: View {
    // MARK: - Types

    private struct MemoryTaskKey: Equatable {
        let target: ProviderSettingsScope?
        let access: BrowserMemoryAccess
        let query: String
        let generation: UInt64
        let revision: UInt64
    }

    private enum ChatNews { case all, needed, none }

    // MARK: - Variables

    let browser: BrowserStore
    let ohm: OhmIntelligenceHost?
    #if os(macOS)
        @Binding var focusedProviderID: String?
        @State private var showsMemory = false
        @State private var showsSchedules = false
        @State private var showsActivityWatcher = false
        @State private var scheduledTasks: [OhmScheduledTask] = []
        @State private var scheduleError: String?
        @AppStorage("ohm.ask.notifies") private var notifies = true
        @AppStorage("ohm.ask.notifiesOnlyWhenNeeded") private var notifiesOnlyWhenNeeded = false
        @AppStorage("ohm.ask.completionSound") private var completionSound = false
        @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard
        @AppStorage(AskCompactionLimit.storageKey) private var compactTokens = 0
        @State private var externalFolders =
            OhmLocalMemoryBackend.canUseExternalFolders ? ExternalMemoryPreferences.load() : []
        @State private var choosesNotesFolder = false
        @State private var chosenScope = ProviderSettingsScope.thisMac
    #else
        let onOpenDevices: () -> Void
        @State private var chosenScope: ProviderSettingsScope?
        @AppStorage("ohm.ask.attachesPage") private var attachesPageByDefault = true
        @AppStorage(OrbitGeneralSettingsPane.workingShelfKey) private var workingShelfEnabled = true
    #endif
    @State private var loadedTarget: ProviderSettingsScope?
    @State private var linkedMemory: MemorySessionStore?
    @State private var linkedSpace: UUID?
    @State private var onlyShared = false
    @State private var memoryQuery = ""
    @State private var memoryNotes: [BrowserMemoryBlockRow] = []
    @State private var memoryGeneration: UInt64 = 0
    @State private var newNote = ""
    @State private var newNoteScope = BrowserMemoryScope.shared
    @State private var forgotten: (title: String, note: ForgottenMemory)?
    @State private var scopeWarning: String?
    @State private var isMatching = false

    private var memoryTarget: ProviderSettingsScope? {
        guard let intel = ohm?.intelligence else { return nil }
        let macs = intel.deviceLink.pairedMacs
        #if os(macOS)
            let target = macScope(intel.ask, macs: macs, chosen: chosenScope, fallback: .thisMac, baseID: nil).scope
        #else
            guard let mac = intel.ask.macForNewChat(in: browser.selectedSpaceID) else { return .thisMac }
            let target = macScope(
                intel.ask, macs: macs, chosen: chosenScope ?? .linkedMac(mac.id),
                fallback: .linkedMac(mac.id), baseID: mac.id
            ).scope
        #endif
        if case .linkedMac(let id) = target, !macs.contains(where: { $0.id == id && $0.isReachable }) { return nil }
        return target == .allMacs ? nil : target
    }

    private var displayedMemory: MemorySessionStore? {
        guard let target = memoryTarget, loadedTarget == target, !memoryAccess.isPrivate else { return nil }
        let store = target == .thisMac ? ohm?.intelligence?.memory : linkedMemory
        return store?.access == memoryAccess ? store : nil
    }

    private var memoryTaskKey: MemoryTaskKey {
        .init(
            target: memoryTarget, access: memoryAccess, query: memoryQuery, generation: memoryGeneration,
            revision: memoryTarget == .thisMac ? ohm?.intelligence?.memory.revision ?? 0 : 0)
    }

    /// The Space on screen, unless it is locked, and every other unlocked Space for review alone.
    private var memoryAccess: BrowserMemoryAccess {
        guard !browser.isPrivateBrowsing else { return .init(spaceID: nil, isPrivate: true) }
        let unlocked = Set(unlockedSpaces.map(\.id))
        let shown = browser.selectedSpaceID
        guard unlocked.contains(shown) else { return .init(spaceID: nil, isPrivate: true) }
        if case .linkedMac = memoryTarget {
            let id = loadedTarget == memoryTarget ? (onlyShared ? nil : linkedSpace ?? shown) : shown
            return .init(spaceID: id, isPrivate: false, isRemote: true)
        }
        return .init(spaceID: shown, isPrivate: false, reviewedSpaceIDs: unlocked)
    }

    private var unlockedSpaces: [SpaceModel] {
        browser.core.state.workspaces.values.filter { !$0.kind.isPrivate }.flatMap(\.spaces.models).filter {
            !$0.requiresAuthentication || browser.core.state.spaceAccess[$0.id]?.isUnlocked == true
        }
    }

    // MARK: - Body

    var body: some View {
        content.task(id: memoryTaskKey) { await loadMemory(for: memoryTaskKey) }
            .task(id: memoryTarget) {
                guard case .linkedMac(let id) = memoryTarget,
                    let changes = await ohm?.intelligence?.deviceLink.bridge.memoryChanges(on: id)
                else { return }
                for await _ in changes {
                    guard !Task.isCancelled, memoryTarget == .linkedMac(id) else { return }
                    memoryNotes = []
                    linkedMemory?.invalidateRemoteSummary()
                    memoryGeneration &+= 1
                }
            }
    }

    #if os(macOS)
        @ViewBuilder
        private var content: some View {
            if let ask = ohm?.intelligence?.ask {
                let macs = macScope(
                    ask, macs: ohm?.intelligence?.deviceLink.pairedMacs ?? [], chosen: chosenScope,
                    fallback: .thisMac, baseID: nil)
                VStack(spacing: 0) {
                    if !macs.macs.isEmpty { scopeRows(macs) }
                    OrbitProviderSettingsPane(
                        ask: ask, settingsScope: macs.scope, focusedProviderID: $focusedProviderID
                    ) {
                        permissionRows(macs)
                        chatRows(macs)
                    }
                    .id(macs.scope)
                    if macs.scope != .allMacs { managementRows }
                }
                .onChange(of: macs.scope) { scopeWarning = nil }
                .onChange(of: focusedProviderID) { _, id in if id != nil { chosenScope = .thisMac } }
                .task(id: scheduleVisibilityKey) { refreshSchedules() }
                .sheet(isPresented: $showsMemory) {
                    if let memory = displayedMemory { memorySheet(memory) }
                }
                .sheet(isPresented: $showsSchedules) { schedulesSheet }
                .sheet(isPresented: $showsActivityWatcher) {
                    OrbitSettingsSheet(height: nil) {
                        OrbitSettingsForm(margin: 0) { OrbitActivityWatcherSettingsRows() }
                    }
                }
            } else {
                OrbitSettingsProgressRow("Starting Ohm intelligence…")
                    .padding(OrbitSettingsMetrics.margin).frame(maxWidth: .infinity)
            }
        }

        // MARK: - Actions - macOS

        private func scopeRows(_ macs: OrbitAskMacScope) -> some View {
            Form {
                OrbitSettingsPopUp("Settings for", selection: scopeBinding(macs)) {
                    Text("This Mac").tag(ProviderSettingsScope.thisMac)
                    linkedMacOptions(macs)
                    Divider()
                    Text("All Macs").tag(ProviderSettingsScope.allMacs)
                }
                ForEach(macs.notes, id: \.self) { OrbitSettingsCaption(Text(verbatim: $0)) }
                OrbitSettingsCaption(failure: scopeWarning)
                if macs.canMatch { Button("Make All Match This Mac") { match(macs) }.disabled(isMatching) }
            }
            .formStyle(.columns).fixedSize().padding(.top, OrbitSettingsMetrics.margin)
        }

        private var chatNews: Binding<ChatNews> {
            Binding(
                get: { notifies ? (notifiesOnlyWhenNeeded ? .needed : .all) : .none },
                set: {
                    notifies = $0 != .none
                    notifiesOnlyWhenNeeded = $0 == .needed
                })
        }

        @ViewBuilder
        private func permissionRows(_ macs: OrbitAskMacScope) -> some View {
            if let permissions = macs.snapshot?.permissions {
                OrbitSettingsPictures(
                    title: "Agent permissions", choices: TrustDialMode.allCases,
                    selection: patchBinding({ permissions.dial }, macs, { .init(trustDial: $0) })
                ) {
                    $0.title.prefix(1) + $0.title.dropFirst().lowercased()
                } picture: {
                    page(under: $0)
                }
                OrbitSettingsCaption(Text(permissions.dial.subtitle))
                if permissions.dial == .handsFree {
                    OrbitSettingsCaption(
                        Text(
                            "After one check with Touch ID or your password, Agents sign in with the passwords, codes and passkeys saved in Ohm, on the websites they belong to, until you choose another mode. Logins you set to Never or Ask keep that."
                        )
                    ).padding(.top, 4)
                }
            }
        }

        private func page(under mode: TrustDialMode) -> some View {
            VStack(alignment: .leading, spacing: 5) {
                OrbitSettingsPictureBar(isAccent: mode == .look)
                OrbitSettingsPictureBar(isAccent: mode == .look, width: 44)
                OrbitSettingsPictureBar(width: 52)
                OrbitSettingsPictureBar(width: 36)
            }
            .padding(7).overlay {
                if mode == .ask {
                    VStack(spacing: 5) {
                        OrbitSettingsPictureBar(width: 26, height: 4)
                        HStack(spacing: 3) {
                            OrbitSettingsPictureBar(width: 14, height: 7)
                            OrbitSettingsPictureBar(isAccent: true, width: 14, height: 7)
                        }
                    }
                    .padding(6).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
                } else if mode == .handsFree {
                    OrbitSettingsPictureBar(isAccent: true, width: 34, height: 13).overlay(alignment: .bottomTrailing) {
                        Image(systemName: "cursorarrow").font(.system(size: 13, weight: .semibold)).offset(x: 3, y: 9)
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
                }.orbitSettingsGroup()
                Toggle("Play sound when a chat finishes", isOn: $completionSound)
                    .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                    .onChange(of: completionSound) { _, on in
                        if on { AudioServicesPlaySystemSound(kSystemSoundID_UserPreferredAlert) }
                    }
                OrbitSettingsPopUp("While a reply is running", selection: $followUpBehavior) {
                    ForEach(AskFollowUpBehavior.allCases) { Text(verbatim: $0.title).tag($0) }
                }.orbitSettingsGroup()
                OrbitSettingsCaption(Text("Return uses your default; ⌘Return uses the other."))
                OrbitSettingsPopUp("Compact chats at", selection: $compactTokens) {
                    Text("Automatic").tag(0)
                    ForEach(AskCompactionLimit.choices, id: \.tokens) {
                        Text("\($0.tokens.formatted(.number.notation(.compactName))) tokens").tag($0.tokens)
                    }
                }.orbitSettingsGroup()
                OrbitSettingsCaption(Text("Applies to Claude and Codex chats."))
            }
            if let snapshot = macs.snapshot, let choice = snapshot.titleChoice {
                chatTitlesPicker(choice, snapshot, macs)
            }
            if macs.scope == .thisMac { AskChatSwipeSettings() }
        }

        /// What Ask keeps on this Mac. It lies under the list, whose height is fixed, so the window grows to show it.
        private var managementRows: some View {
            Form {
                if let memory = displayedMemory {
                    OrbitSettingsRow("Memory") {
                        HStack(spacing: 8) {
                            if let summary = memory.summary {
                                Text("\(summary.sharedNotes) shared · \(summary.spaceNotes) in space")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Button("Manage Memory…") {
                                memoryGeneration &+= 1
                                showsMemory = true
                            }
                        }
                    }
                    automaticLearning(memory)
                    OrbitSettingsCaption(failure: memory.failure)
                    if let waiting = memory.summary?.proposals.count, waiting > 0 {
                        OrbitSettingsCaption(Text("\(waiting) to review"))
                    }
                }
                if memoryTarget == .thisMac {
                    OrbitSettingsRow("Scheduled Tasks") {
                        HStack(spacing: 8) {
                            Text(verbatim: scheduleCountLabel).font(.subheadline).foregroundStyle(.secondary)
                            Button("Manage…") {
                                refreshSchedules()
                                showsSchedules = true
                            }
                        }
                    }
                    OrbitSettingsRow("Context Awareness") { Button("Manage…") { showsActivityWatcher = true } }
                }
            }
            .formStyle(.columns).fixedSize().padding(.bottom, OrbitSettingsMetrics.margin)
        }

        private func memorySheet(_ memory: MemorySessionStore) -> some View {
            let isEmpty = (memory.summary?.proposals ?? []).isEmpty && memoryNotes.isEmpty && forgotten == nil
            return OrbitSettingsSheet(closesOnReturn: false) {
                remoteSpacePicker(memory)
                OrbitSettingsSearchField(text: $memoryQuery)
                OrbitSettingsCaption(failure: memory.failure.flatMap { $0.isEmpty ? nil : $0 })
                List {
                    proposalsSection(memory)
                    memoryNoteRows(memory)
                }
                .orbitSettingsList(empty: isEmpty ? "No Memory Notes" : nil)
                HStack {
                    TextField("New Note", text: $newNote)
                    newNoteScopePicker.fixedSize()
                    addNoteButton(memory).keyboardShortcut(.defaultAction)
                }
                if !memory.access.isRemote, !externalFolders.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(externalFolders, id: \.self) { folder in
                            HStack {
                                Label(URL(fileURLWithPath: folder).lastPathComponent, systemImage: "folder")
                                    .font(.subheadline).help(folder)
                                Spacer()
                                Button("Remove") {
                                    saveExternalFolders(externalFolders.filter { $0 != folder })
                                }.buttonStyle(.link)
                            }
                        }
                    }
                }
            } actions: {
                if let url = memory.summary?.vaultURL {
                    Button("Show in Finder") { OrbitSettingsPlatform.revealInFinder(url) }
                }
                if !memory.access.isRemote, OhmLocalMemoryBackend.canUseExternalFolders {
                    Button("Add Notes Folder…") { choosesNotesFolder = true }
                }
                if let summary = memory.summary {
                    OrbitSettingsCaption(Text("\(summary.sharedNotes) shared · \(summary.spaceNotes) in space"))
                }
            }
            .fileImporter(isPresented: $choosesNotesFolder, allowedContentTypes: [.folder]) { result in
                guard case .success(let url) = result else { return }
                saveExternalFolders(externalFolders + [url.path])
            }
        }

        private func saveExternalFolders(_ folders: [String]) {
            guard OhmLocalMemoryBackend.canUseExternalFolders else { return }
            ExternalMemoryPreferences.save(folders)
            externalFolders = ExternalMemoryPreferences.load()
            memoryGeneration &+= 1
        }

        private var scheduleVisibilityKey: Set<UUID> {
            Set(unlockedSpaces.map(\.id))
        }

        private var visibleScheduledTasks: [OhmScheduledTask] {
            scheduledTasks.filter(isTaskSpaceVisible)
        }

        private var scheduleCountLabel: String {
            let tasks = visibleScheduledTasks
            let active = tasks.count(where: \.enabled)
            if active > 0 { return String(localized: "\(active) active") }
            return tasks.isEmpty ? String(localized: "None") : String(localized: "\(tasks.count) paused")
        }

        private var schedulesSheet: some View {
            let tasks = visibleScheduledTasks
            return OrbitSettingsSheet {
                OrbitSettingsCaption(failure: scheduleError)
                List { ForEach(tasks) { scheduleRow($0) } }
                    .orbitSettingsList(empty: tasks.isEmpty ? "No scheduled tasks" : nil)
            } actions: {
                if !tasks.isEmpty { OrbitSettingsCaption(Text(verbatim: scheduleCountLabel)) }
            }
        }

        private func scheduleRow(_ task: OhmScheduledTask) -> some View {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: task.title).foregroundStyle(task.enabled ? .primary : .secondary)
                    Text(verbatim: task.prompt).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    Text(verbatim: scheduleMeta(task)).font(.caption).foregroundStyle(.secondary)
                    if let error = task.lastError, !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(OhmStatusTone.danger.color).lineLimit(2)
                    }
                }
                Spacer()
                let toggleLabel = task.enabled ? String(localized: "Pause") : String(localized: "Resume")
                Button {
                    toggleSchedule(task)
                } label: {
                    Image(systemName: task.enabled ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.borderless).help(toggleLabel).accessibilityLabel(toggleLabel)
                Button(role: .destructive) {
                    deleteSchedule(task)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless).foregroundStyle(OhmStatusTone.danger.color)
                .help(String(localized: "Delete")).accessibilityLabel(String(localized: "Delete"))
            }
        }

        private func scheduleMeta(_ task: OhmScheduledTask) -> String {
            let cadence = scheduleSummary(task.schedule)
            guard task.enabled else { return String(localized: "\(cadence) · Paused") }
            guard let next = task.nextRunAt else { return cadence }
            return String(localized: "\(cadence) · Next \(next.formatted(date: .abbreviated, time: .shortened))")
        }

        private func scheduleSummary(_ schedule: OhmTaskSchedule) -> String {
            switch schedule {
            case .interval(let seconds):
                if seconds.isMultiple(of: 86_400) {
                    let n = seconds / 86_400
                    return n == 1 ? String(localized: "Every day") : String(localized: "Every \(n) days")
                }
                if seconds.isMultiple(of: 3_600) {
                    let n = seconds / 3_600
                    return n == 1 ? String(localized: "Every hour") : String(localized: "Every \(n) hours")
                }
                if seconds.isMultiple(of: 60) {
                    let n = seconds / 60
                    return n == 1 ? String(localized: "Every minute") : String(localized: "Every \(n) minutes")
                }
                return String(localized: "Every \(seconds) seconds")
            case .fixedTime(let hour, let minute, let weekdays):
                let time =
                    Calendar.current.date(from: DateComponents(hour: hour, minute: minute))?
                    .formatted(date: .omitted, time: .shortened) ?? String(format: "%02d:%02d", hour, minute)
                let days = Set((weekdays ?? []).filter { (1...7).contains($0) }).sorted()
                guard !days.isEmpty, days.count < 7 else { return String(localized: "Daily at \(time)") }
                let names = days.map { Calendar.current.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
                return String(localized: "\(names) at \(time)")
            case .once(let runAt):
                return String(localized: "Once at \(runAt.formatted(date: .abbreviated, time: .shortened))")
            }
        }

        private func isTaskSpaceVisible(_ task: OhmScheduledTask) -> Bool {
            guard let ask = ohm?.intelligence?.ask else { return false }
            if let spaceID = task.ownerSpaceID {
                if ask.isPrivateSpace?(spaceID) == true { return false }
                if let workspace = browser.core.state.workspaces.values.first(where: {
                    $0.spaces.model(spaceID) != nil
                }) {
                    if workspace.kind.isPrivate { return false }
                    if let space = workspace.spaces.model(spaceID),
                        space.requiresAuthentication,
                        browser.core.state.spaceAccess[spaceID]?.isUnlocked != true
                    {
                        return false
                    }
                }
                if ask.isSpaceLocked?(spaceID) == true { return false }
            }
            if let boundThreadID = task.boundThreadID, let thread = ask.threadMetadata(boundThreadID) {
                return ask.isVisible(thread)
            }
            return true
        }

        private func withScheduleStore(_ action: (OhmScheduledTaskStore) throws -> Void) {
            let liveStore = ohm?.intelligence?.ask.scheduledTaskStore
            let store = liveStore ?? OhmScheduledTaskStore()
            defer { if liveStore == nil { store.stopTimer() } }
            do {
                scheduleError = nil
                try action(store)
            } catch {
                scheduleError = error.localizedDescription
            }
            scheduledTasks = store.allTasks().filter(isTaskSpaceVisible)
        }

        private func refreshSchedules() { withScheduleStore { _ in } }

        private func mutateSchedule(_ task: OhmScheduledTask, _ action: (OhmScheduledTaskStore) throws -> Void) {
            guard isTaskSpaceVisible(task) else {
                scheduleError = String(localized: "This task’s Space is locked.")
                refreshSchedules()
                return
            }
            withScheduleStore { store in
                guard
                    let current = store.task(
                        id: task.id, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID),
                    isTaskSpaceVisible(current)
                else {
                    scheduleError = String(localized: "This task’s Space is locked.")
                    return
                }
                try action(store)
            }
        }

        private func toggleSchedule(_ task: OhmScheduledTask) {
            mutateSchedule(task) { store in
                if task.enabled {
                    try store.pause(id: task.id, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID)
                } else {
                    try store.resume(id: task.id, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID)
                }
            }
        }

        private func deleteSchedule(_ task: OhmScheduledTask) {
            mutateSchedule(task) { store in
                try store.delete(id: task.id, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID)
            }
        }
    #else
        private var content: some View {
            Form {
                if let deviceLink = ohm?.intelligence?.deviceLink {
                    mobileAskSection(deviceLink)
                    AskChatSwipeSettings()
                    if let ask = ohm?.intelligence?.ask, let mac = ask.macForNewChat(in: browser.selectedSpaceID) {
                        mobileMacSections(
                            macScope(
                                ask, macs: deviceLink.pairedMacs, chosen: chosenScope ?? .linkedMac(mac.id),
                                fallback: .linkedMac(mac.id), baseID: mac.id))
                    }
                } else {
                    Section("Agents") { OrbitSettingsProgressRow("Starting Ohm intelligence…") }
                }
                if let memory = displayedMemory { memorySections(memory) }
            }
            .formStyle(.grouped)
        }
    #endif

    // MARK: - Actions - Shared Helpers

    private func macScope(
        _ ask: AskSessionStore, macs: [BrowserLinkedDevice], chosen: ProviderSettingsScope,
        fallback: ProviderSettingsScope, baseID: UUID?
    ) -> OrbitAskMacScope {
        let isValid =
            switch chosen {
            case .thisMac: baseID == nil
            case .linkedMac(let id): macs.contains { $0.id == id }
            case .allMacs: baseID != nil || !macs.isEmpty
            }
        return OrbitAskMacScope(ask: ask, macs: macs, scope: isValid ? chosen : fallback, baseID: baseID)
    }

    private func linkedMacOptions(_ macs: OrbitAskMacScope) -> some View {
        ForEach(macs.macs) { mac in
            Text(mac.isReachable ? mac.name : "\(mac.name) (Offline)").tag(ProviderSettingsScope.linkedMac(mac.id))
        }
    }

    private func scopeBinding(_ macs: OrbitAskMacScope) -> Binding<ProviderSettingsScope> {
        Binding(get: { macs.scope }, set: { chosenScope = $0 })
    }

    private func patchBinding<T>(
        _ get: @escaping () -> T, _ macs: OrbitAskMacScope, _ patch: @escaping (T) -> RemoteProviderSettingsPatch
    ) -> Binding<T> { Binding(get: get, set: { send(patch($0), to: macs) }) }

    @ViewBuilder
    private func chatTitlesPicker(
        _ choice: ChatTitleChoice, _ snapshot: RemoteProviderSettingsSnapshot, _ macs: OrbitAskMacScope
    ) -> some View {
        let binding = patchBinding({ choice }, macs, { .init(titleChoice: $0) })
        let note = OrbitChatTitleOptions.note(for: choice, snapshot: snapshot)
        #if os(macOS)
            OrbitSettingsPopUp("Chat titles", selection: binding) {
                OrbitChatTitleOptions(choice: choice, snapshot: snapshot)
            }
            if let note { OrbitSettingsCaption(Text(verbatim: note)) }
        #else
            Picker(selection: binding) {
                OrbitChatTitleOptions(choice: choice, snapshot: snapshot)
            } label: {
                Text("Chat Titles")
                if let note { Text(verbatim: note) }
            }
        #endif
    }

    @ViewBuilder
    private func proposalsSection(_ memory: MemorySessionStore) -> some View {
        let proposals = memory.summary?.proposals ?? []
        if !proposals.isEmpty {
            Section("Pending Review") {
                ForEach(proposals) { p in
                    memoryRow(proposalTitle(p), p.body, warning: p.warning, expands: true) {
                        Button("Approve") {
                            mutate(memory) { await memory.approveProposal(blockID: p.id, expectedDigest: p.digest) }
                        }.buttonStyle(.borderless)
                        Button("Reject", role: .destructive) {
                            mutate(memory) { await memory.rejectProposal(blockID: p.id, expectedDigest: p.digest) }
                        }.buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    /// The note's title, with its Space's name when that isn't the one on screen.
    private func proposalTitle(_ proposal: BrowserMemoryProposal) -> String {
        guard let id = proposal.spaceID, id != memoryAccess.spaceID,
            let name = memoryAccess.isRemote
                ? displayedMemory?.summary?.spaces[id]
                : unlockedSpaces.first(where: { $0.id == id })?.settings.name
        else { return proposal.title }
        return "\(proposal.title) · \(name)"
    }

    @ViewBuilder
    private var newNoteScopePicker: some View {
        if memoryAccess.spaceID != nil {
            Picker("Space", selection: $newNoteScope) {
                Text("Every Space").tag(BrowserMemoryScope.shared)
                Text("This Space").tag(BrowserMemoryScope.space)
            }
            #if os(macOS)
                .labelsHidden()
            #endif
        }
    }

    private func addNoteButton(_ memory: MemorySessionStore) -> some View {
        let text = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
        return Button("Add") {
            mutate(memory) { if await memory.remember(text, scope: newNoteScope) { newNote = "" } }
        }
        .disabled(text.isEmpty || memoryAccess.isPrivate)
    }

    @ViewBuilder
    private func memoryNoteRows(_ memory: MemorySessionStore) -> some View {
        if let forgotten {
            HStack {
                Text("“\(forgotten.title)” forgotten").foregroundStyle(.secondary)
                Spacer()
                Button("Undo") {
                    self.forgotten = nil
                    mutate(memory) { await memory.bringBack(forgotten.note) }
                }
                #if os(macOS)
                    .buttonStyle(.link)
                #endif
            }
        }
        ForEach(memoryNotes) { note in
            let row = memoryRow(note.title, note.excerpt) {
                if note.isExternal {
                    Text(verbatim: note.scopeLabel).font(.caption).foregroundStyle(.secondary).help(note.filePath)
                } else {
                    #if os(macOS)
                        Button("Forget") { forget(note, in: memory) }.buttonStyle(.link)
                    #else
                        Button("Forget", role: .destructive) { forget(note, in: memory) }.buttonStyle(.borderless)
                    #endif
                }
            }
            #if os(macOS)
                row
            #else
                row.swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button("Forget", systemImage: "trash") { forget(note, in: memory) }
                        .tint(OhmStatusTone.danger.color)
                }
            #endif
        }
    }

    private func memoryRow(
        _ title: String, _ text: String, warning: String? = nil, expands: Bool = false,
        @ViewBuilder buttons: () -> some View
    ) -> some View {
        #if os(macOS)
            let isMobile = false
        #else
            let isMobile = true
        #endif
        return HStack(alignment: isMobile ? .top : .center, spacing: isMobile ? 10 : nil) {
            VStack(alignment: .leading, spacing: isMobile ? 2 : nil) {
                Text(verbatim: title).fontWeight(isMobile ? .medium : nil)
                let body = Text(verbatim: text).font(isMobile ? .caption : .subheadline).foregroundStyle(.secondary)
                if isMobile && expands {
                    body.fixedSize(horizontal: false, vertical: true)
                } else {
                    body.lineLimit(!isMobile && warning != nil ? nil : 2)
                }
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.caption)
                        .foregroundStyle(OhmStatusTone.warning.color)
                }
            }
            Spacer()
            buttons()
        }
    }

    private func forget(_ note: BrowserMemoryBlockRow, in memory: MemorySessionStore) {
        let access = memory.access
        mutate(memory) {
            let change = await memory.forget(blockID: note.id)
            guard memory === displayedMemory, access == memory.access else { return }
            forgotten = change.map { (note.title, $0) }
        }
    }

    // MARK: - Actions - Scope & Data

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

    @ViewBuilder
    private func automaticLearning(_ memory: MemorySessionStore) -> some View {
        if let summary = memory.summary, summary.enabled {
            Toggle(
                "Learn from chats automatically",
                isOn: Binding(
                    get: { summary.proactiveEnabled },
                    set: { enabled in mutate(memory) { await memory.setProactive(enabled) } }))
        }
    }

    @ViewBuilder
    private func remoteSpacePicker(_ memory: MemorySessionStore) -> some View {
        if let spaces = memory.summary?.spaces, !spaces.isEmpty {
            Picker("Space", selection: Binding(get: { memoryAccess.spaceID }, set: { linkedSpace = $0 })) {
                ForEach(spaces.keys.sorted { spaces[$0, default: ""] < spaces[$1, default: ""] }, id: \.self) { id in
                    Text(verbatim: spaces[id, default: ""]).tag(Optional(id))
                }
            }
        }
    }

    private func loadMemory(for key: MemoryTaskKey) async {
        guard let intel = ohm?.activate() else { return }
        if loadedTarget != key.target {
            memoryNotes = []
            forgotten = nil
            newNote = ""
            newNoteScope = .shared
            onlyShared = false
            linkedMemory = nil
            linkedSpace = nil
            loadedTarget = key.target
            memoryQuery = ""
            if case .linkedMac(let id) = key.target {
                linkedMemory = MemorySessionStore(
                    backend: OhmLinkedMemoryBackend(bridge: intel.deviceLink.bridge, host: id))
            }
        }
        guard let target = key.target else { return }
        guard let memory = target == .thisMac ? intel.memory : linkedMemory else { return }
        if memory.access != key.access {
            memoryNotes = []
            forgotten = nil
            newNote = ""
            newNoteScope = .shared
            memory.access = key.access
        }
        guard !key.access.isPrivate, key == memoryTaskKey else { return }
        if !key.query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        }
        await memory.refresh()
        guard !Task.isCancelled, key == memoryTaskKey else { return }
        guard let summary = memory.summary, memory.failure == nil else {
            memoryNotes = []
            forgotten = nil
            return
        }
        if key.access.isRemote, key.access.spaceID.flatMap({ summary.spaces[$0] }) == nil {
            onlyShared = summary.spaces.isEmpty
            linkedSpace = summary.spaces.keys.min { summary.spaces[$0, default: ""] < summary.spaces[$1, default: ""] }
            guard key == memoryTaskKey else { return }
        }
        let results = await memory.blocks(matching: key.query)
        guard !Task.isCancelled, key == memoryTaskKey else { return }
        memoryNotes = results.filter { !$0.isPendingApproval }
    }

    private func mutate(_ memory: MemorySessionStore, _ action: @escaping @MainActor () async -> Void) {
        let expected = memoryAccess
        Task {
            guard memory === displayedMemory, memory.access == expected else { return }
            await action()
            guard memory === displayedMemory, memory.access == expected, memory.failure == nil else { return }
            memoryGeneration &+= 1
        }
    }

    // MARK: - Actions - iOS

    #if os(iOS)
        private func mobileAskSection(_ deviceLink: DeviceLinkSessionStore) -> some View {
            let runsOnDevice = deviceLink.pairedMacs.isEmpty && ohm?.intelligence?.ask.runsLocally == true
            return Section {
                Toggle("Attach Current Page by Default", isOn: $attachesPageByDefault)
                Toggle(isOn: $workingShelfEnabled) {
                    Text("Working section")
                    Text("Group chats running in the background into a collapsible Working section.")
                }
                if deviceLink.pairedMacs.isEmpty { Button("Open Devices Settings", action: onOpenDevices) }
            } header: {
                Text(runsOnDevice ? "Agents on This Device" : "Agents on Your Mac")
            } footer: {
                if runsOnDevice {
                    Text(
                        "On-device Apple Intelligence is ready. Pair a Mac in Settings > Devices to add coding agents and remote tools."
                    )
                } else {
                    Text(
                        deviceLink.pairedMacs.isEmpty
                            ? "Agents run on your Mac. Connect to one in Settings > Devices."
                            : "Agents run on your Mac and follow the permissions you set there.")
                }
            }
        }

        @ViewBuilder
        private func mobileMacSections(_ macs: OrbitAskMacScope) -> some View {
            Section {
                Picker("Settings For", selection: scopeBinding(macs)) {
                    linkedMacOptions(macs)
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
                let disabled: Bool = {
                    if case .linkedMac(let id) = macs.scope { return macs.ask.silence(of: id) != nil }
                    return false
                }()
                mobileProviderSection(snapshot, macs).disabled(disabled)
                Section {
                    if let permissions = snapshot.permissions {
                        Picker(
                            "Agent Permissions",
                            selection: patchBinding({ permissions.dial }, macs, { .init(trustDial: $0) })
                        ) { ForEach(TrustDialMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                    }
                    if let choice = snapshot.titleChoice { chatTitlesPicker(choice, snapshot, macs) }
                }.disabled(disabled)
            }
        }

        private func mobileProviderSection(
            _ snapshot: RemoteProviderSettingsSnapshot, _ macs: OrbitAskMacScope
        ) -> some View {
            Section("Providers") {
                ForEach(snapshot.providers.filter(\.isInstalled)) { provider in
                    Toggle(
                        isOn: patchBinding(
                            { provider.isEnabled }, macs, { .init(providerID: provider.id, isEnabled: $0) })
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
                            selection: patchBinding({ model.id }, macs) { id in
                                let hostID: UUID? =
                                    if case .linkedMac(let mac) = macs.scope { mac } else { macs.baseID }
                                return .init(
                                    providerID: provider.id, defaultModelID: id,
                                    defaultEffortID: macs.ask.effort(
                                        forModelID: id, of: provider.id, on: hostID,
                                        setting: provider.models.first { $0.id == id }?.defaultEffortID))
                            }
                        ) { ForEach(provider.models) { Text(verbatim: $0.title).tag($0.id) } }
                        if model.efforts.count > 1 {
                            Picker(
                                "Effort",
                                selection: patchBinding(
                                    { provider.defaultEffortID ?? model.defaultEffortID ?? "" }, macs,
                                    { .init(providerID: provider.id, defaultEffortID: $0) })
                            ) { ForEach(model.efforts) { Text(verbatim: $0.title).tag($0.id) } }
                        }
                    }
                }
            }
        }

        @ViewBuilder
        private func memorySections(_ memory: MemorySessionStore) -> some View {
            proposalsSection(memory)
            Section("Manage Memory") {
                automaticLearning(memory)
                remoteSpacePicker(memory)
                if let failure = memory.failure, !failure.isEmpty {
                    Text(failure).font(.caption).foregroundStyle(OhmStatusTone.danger.color)
                }
                if let summary = memory.summary {
                    Text("\(summary.sharedNotes) shared · \(summary.spaceNotes) in space")
                }
                TextField("New Note", text: $newNote, axis: .vertical)
                newNoteScopePicker
                addNoteButton(memory)
                TextField("Search", text: $memoryQuery)
                memoryNoteRows(memory)
                if memoryNotes.isEmpty { Text("No Notes").foregroundStyle(.secondary) }
            }
        }
    #endif
}

// MARK: - Chat Titles

struct OrbitChatTitleOptions: View {
    // MARK: - Variables

    let choice: ChatTitleChoice
    let snapshot: RemoteProviderSettingsSnapshot?
    private var models: [ChatTitleModel] { snapshot?.titleModels ?? [] }

    private var automatic: ChatTitleModel? {
        snapshot.flatMap { ChatTitleChoice.automatic.candidates(from: models, for: Self.defaultProviderID($0)).first }
    }

    private var providers: [(id: String, title: String)] {
        models.reduce(into: []) { found, m in
            if !found.contains(where: { $0.id == m.providerID }) { found.append((m.providerID, m.providerTitle)) }
        }
    }

    // MARK: - Body

    var body: some View {
        Group { if let automatic { Text("Automatic (\(automatic.title))") } else { Text("Automatic") } }
            .tag(ChatTitleChoice.automatic)
        ForEach(providers, id: \.id) { provider in
            Section(provider.title) {
                ForEach(models.filter { $0.providerID == provider.id }) { m in
                    Text(verbatim: m.title).tag(ChatTitleChoice.model(providerID: m.providerID, modelID: m.modelID))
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

    static func note(for choice: ChatTitleChoice, snapshot: RemoteProviderSettingsSnapshot?) -> String? {
        guard choice == .automatic, let snapshot else { return nil }
        let models = snapshot.titleModels ?? []
        let notes = snapshot.providers.filter(\.isReadyToRun).compactMap { provider -> String? in
            guard let pick = choice.candidates(from: models, for: provider.id).first else { return nil }
            if pick.providerID != provider.id {
                return String(
                    localized: "\(provider.title) lists no small model, so \(pick.providerTitle) names its chats.")
            }
            return provider.id == defaultProviderID(snapshot)
                ? nil : String(localized: "\(provider.title) chats use \(pick.title).")
        }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    private static func defaultProviderID(_ snapshot: RemoteProviderSettingsSnapshot) -> String? {
        let ready = snapshot.providers.filter(\.isReadyToRun)
        return (ready.first { $0.id == snapshot.defaultProviderID } ?? ready.first)?.id
    }
}
