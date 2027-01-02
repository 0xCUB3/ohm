import OhmCore
import OhmMemory
import SwiftUI

#if os(macOS)
    import AudioToolbox
    import OhmAgentRuntime
#endif

// MARK: - AI & Memory

struct OrbitAIMemorySettingsPane: View {
    // MARK: - Types

    private struct MemoryTaskKey: Equatable {
        let target: ProviderSettingsScope?
        let access: BrowserMemoryAccess
        let managing: Bool
        let generation: UInt64
        let revision: UInt64
    }

    private enum ChatNews { case all, needed, none }

    // MARK: - Variables

    let browser: BrowserStore
    let ohm: OhmIntelligenceHost?
    #if os(macOS)
        @Binding var focusedProviderID: String?
        @Environment(\.revealsClankerMode) private var revealsClankerMode
        @State private var optionDown = false
        @State private var showsChats = false
        @State private var showsSchedules = false
        @State private var showsVoice = false
        @State private var scheduledTasks: [OhmScheduledTask] = []
        @State private var scheduleError: String?
        @State private var editingSchedule: OhmScheduledTask?
        @State private var showsWebhookAccess = false
        @State private var funnelURL: URL?
        @AppStorage("webhookPublicBaseURL") private var publicBase = ""
        @AppStorage("ohm.ask.notifies") private var notifies = true
        @AppStorage("ohm.ask.notifiesOnlyWhenNeeded") private var notifiesOnlyWhenNeeded = false
        @AppStorage("ohm.ask.completionSound") private var completionSound = false
        @AppStorage(OrbitGeneralSettingsPane.workingShelfKey) private var workingShelfEnabled = true
        @AppStorage(AskChatRowStyle.storageKey) private var chatRowStyle = AskChatRowStyle.standard
        @AppStorage(AgentTabLifetime.storageKey, store: AgentTabLifetime.defaults)
        private var agentTabLifetime = AgentTabLifetime.standard
        @AppStorage(AskFollowUpBehavior.storageKey) private var followUpBehavior = AskFollowUpBehavior.standard
        @AppStorage(AskCompactionLimit.storageKey) private var compactTokens = 0
        @AppStorage(AskSessionStore.autoOffloadDefaultsKey) private var autoOffloadWhenBusy = false
        @State private var chosenScope = ProviderSettingsScope.thisMac
    #else
        let onOpenDevices: () -> Void
        @State private var revealsClankerMode = false
        @State private var chosenScope: ProviderSettingsScope?
        @AppStorage("ohm.ask.attachesPage") private var attachesPageByDefault = true
        @AppStorage(OrbitGeneralSettingsPane.workingShelfKey) private var workingShelfEnabled = true
        @AppStorage(AskChatRowStyle.storageKey) private var chatRowStyle = AskChatRowStyle.standard
    #endif
    @State private var loadedTarget: ProviderSettingsScope?
    @State private var linkedMemory: MemorySessionStore?
    @State private var linkedSpace: UUID?
    @State private var onlyShared = false
    @State private var showsMemory = false
    @State private var memoryGeneration: UInt64 = 0
    @State private var newNote = ""
    @State private var newNoteScope = BrowserMemoryScope.shared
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
            target: memoryTarget, access: memoryAccess, managing: showsMemory, generation: memoryGeneration,
            revision: displayedMemory?.revision ?? 0)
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

    private var clankerToggle: some View {
        Toggle("Clanker Mode", isOn: Bindable(AgentTerminology.shared).clankerMode)
    }

    // MARK: - Body

    var body: some View {
        content.task(id: memoryTaskKey) { await loadMemory(for: memoryTaskKey) }
            .sheet(isPresented: $showsMemory) {
                if let memory = displayedMemory {
                    memorySheet(memory).id(memory.access)
                } else {
                    ProgressView()
                }
            }
            #if os(macOS)
                .onAppear { optionDown = NSEvent.modifierFlags.contains(.option) }
                .onModifierKeysChanged(mask: .option) { _, keys in optionDown = keys.contains(.option) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    optionDown = false
                }
            #else
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text(AgentTerminology.shared.title).font(.headline).accessibilityAddTraits(.isHeader)
                        .onTapGesture(count: 5) { revealsClankerMode = true }
                    }
                }
            #endif
            .onChange(of: memoryTarget) { showsMemory = false }
            .onChange(of: memoryAccess.isPrivate) { if memoryAccess.isPrivate { showsMemory = false } }
            .task(id: memoryTarget) {
                guard case .linkedMac(let id) = memoryTarget,
                    let changes = await ohm?.intelligence?.deviceLink.bridge.memoryChanges(on: id)
                else { return }
                for await _ in changes {
                    guard !Task.isCancelled, memoryTarget == .linkedMac(id) else { return }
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
                    if revealsClankerMode || optionDown || AgentTerminology.shared.clankerMode {
                        clankerToggle.padding(.top, OrbitSettingsMetrics.margin)
                    }
                    if !macs.macs.isEmpty { scopeRows(macs) }
                    OrbitProviderSettingsPane(
                        ask: ask, settingsScope: macs.scope, focusedProviderID: $focusedProviderID
                    ) {
                        permissionRows(macs)
                        if macs.scope == .thisMac {
                            OrbitSettingsPopUp(
                                AgentTerminology.shared.clankerMode
                                    ? "Close clanker tabs after" : "Close agent tabs after",
                                selection: $agentTabLifetime
                            ) {
                                ForEach(AgentTabLifetime.all, id: \.self) { Text(verbatim: $0.title).tag($0) }
                            }.orbitSettingsGroup()
                            OrbitConnectedAgentsRows(failure: ohm?.commandLineFailure)
                        }
                        managementRows(macs)
                    }
                    .id(macs.scope)
                }
                .onChange(of: macs.scope) { scopeWarning = nil }
                .onChange(of: focusedProviderID) { _, id in if id != nil { chosenScope = .thisMac } }
                .task(id: scheduleVisibilityKey) { refreshSchedules() }
                .sheet(isPresented: $showsChats) {
                    OrbitSettingsSheet("Chats", height: nil) {
                        OrbitSettingsForm(margin: 0) { chatRows(macs) }
                    }
                }
                .sheet(isPresented: $showsSchedules) { schedulesSheet }
                .sheet(isPresented: $showsVoice) {
                    OrbitSettingsSheet("Voice & Dictation", height: 520) {
                        ScrollView {
                            OhmVoiceSettings(watcher: OhmMenuBarWatcher.shared)
                                .padding(.vertical, 4)
                        }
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
                    title: AgentTerminology.shared.clankerMode ? "Clanker permissions" : "Agent permissions",
                    choices: TrustDialMode.allCases,
                    selection: patchBinding({ permissions.dial }, macs, { .init(trustDial: $0) })
                ) {
                    $0.title.prefix(1) + $0.title.dropFirst().lowercased()
                } picture: {
                    page(under: $0)
                }
                if permissions.dial == .handsFree {
                    OrbitSettingsCaption(
                        Text(
                            "Agents work on their own and ask before paying. After one Touch ID or password check, they can use saved logins on the sites they belong to. They ask for logins set to Ask and skip those set to Never."
                        )
                    )
                } else {
                    OrbitSettingsCaption(Text(permissions.dial.subtitle))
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
                }
                Toggle("Play sound when a chat finishes", isOn: $completionSound)
                    .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                    .onChange(of: completionSound) { _, on in
                        if on { AudioServicesPlaySystemSound(kSystemSoundID_UserPreferredAlert) }
                    }
                Toggle("Group background chats in Working", isOn: $workingShelfEnabled)
                    .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                OrbitSettingsPopUp("Chat rows", selection: $chatRowStyle) {
                    ForEach(AskChatRowStyle.all, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }.orbitSettingsGroup()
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

        @ViewBuilder
        private func managementRows(_ macs: OrbitAskMacScope) -> some View {
            if macs.scope == .thisMac, !macs.macs.isEmpty {
                Toggle("Offload When Busy", isOn: $autoOffloadWhenBusy)
                    .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                    .orbitSettingsGroup()
            }
            if macs.scope == .thisMac || macs.snapshot?.titleChoice != nil {
                OrbitSettingsRow("Chats") { Button("Manage…") { showsChats = true } }.orbitSettingsGroup()
            }
            if macs.scope == .thisMac { OrbitMCPServersRow() }
            if macs.scope != .allMacs, let memory = displayedMemory {
                OrbitSettingsRow("Memory") { memoryControls(memory) }
                OrbitSettingsCaption(failure: memory.failure)
                if let waiting = memory.summary?.proposals.count, waiting > 0 {
                    OrbitSettingsCaption(Text("\(waiting) to review"))
                }
            }
            if macs.scope != .allMacs, memoryTarget == .thisMac {
                OrbitSettingsRow("Scheduled tasks") {
                    HStack(spacing: 8) {
                        Button("Manage…") {
                            refreshSchedules()
                            showsSchedules = true
                        }
                        Text(verbatim: scheduleCountLabel).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                OrbitSettingsRow("Context awareness") {
                    Button("Manage…") { OhmMenuBarWatcher.shared.showsSettings = true }
                }
                OrbitSettingsRow("Voice & dictation") { Button("Manage…") { showsVoice = true } }
            }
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

        private var scheduleStore: OhmScheduledTaskStore? { ohm?.intelligence?.ask.scheduledTaskStore }

        private var schedulesSheet: some View {
            let tasks = visibleScheduledTasks
            return OrbitSettingsSheet("Scheduled Tasks", height: 480) {
                OrbitSettingsCaption(failure: scheduleError)
                List { ForEach(tasks) { scheduleRow($0) } }
                    .orbitSettingsList(empty: tasks.isEmpty ? "No scheduled tasks" : nil)
            } actions: {
                Button {
                    let space = browser.selectedSpaceID
                    guard scheduleVisibilityKey.contains(space) else { return }
                    editingSchedule = OhmScheduledTask(
                        title: "", prompt: "", schedule: .interval(everySeconds: 600), ownerSpaceID: space)
                } label: {
                    Label("New Task", systemImage: "plus")
                }
                .disabled(
                    browser.isPrivateBrowsing
                        || !scheduleVisibilityKey.contains(browser.selectedSpaceID))
                Button("Webhook Access…") { showsWebhookAccess = true }
                if !tasks.isEmpty { OrbitSettingsCaption(Text(verbatim: scheduleCountLabel)) }
            }
            .task(id: scheduleStore?.webhookServer?.port) {
                funnelURL = await scheduleStore?.webhookServer?.detectedFunnel()
            }
            .task {
                if let ask = ohm?.intelligence?.ask, ask.runsLocally, ask.providers.isEmpty {
                    await ask.refreshProviders()
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: OhmScheduledTaskStore.tasksChanged).receive(
                    on: DispatchQueue.main)
            ) { _ in
                refreshSchedules()
            }
            .sheet(item: $editingSchedule) { task in
                let ask = ohm?.intelligence?.ask
                let threads =
                    ask?.visibleThreads.filter {
                        $0.spaceID == task.ownerSpaceID && $0.hostDeviceID == nil && !$0.isDelegatedChild
                            && ask?.touchesPrivateSpace($0) == false
                    } ?? []
                ScheduleEditor(
                    task: task, existing: tasks.contains(where: { $0.id == task.id }), threads: threads,
                    ask: ask, save: saveSchedule)
            }
            .sheet(isPresented: $showsWebhookAccess) {
                if let server = scheduleStore?.webhookServer {
                    WebhookAccess(server: server, base: $publicBase, funnelURL: $funnelURL)
                }
            }
        }

        private func badge(_ title: String) -> some View {
            Text(verbatim: title).font(.caption).lineLimit(1).padding(.horizontal, 7).padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
        }

        private func status(_ task: OhmScheduledTask) -> String {
            if !task.enabled && !task.schedule.isOnce { return String(localized: "Paused") }
            switch task.lastStatus {
            case .skipped, .skippedByGate:
                return task.lastStatusNote ?? String(localized: "Skipped · 0 tokens")
            case .failed: return String(localized: "Error")
            case .succeeded: return String(localized: "Ran")
            case nil: return task.enabled ? String(localized: "Ready") : String(localized: "Paused")
            }
        }

        private func modelBadge(_ task: OhmScheduledTask) -> String? {
            guard task.providerID != nil || task.modelID != nil else { return nil }
            let provider = ohm?.intelligence?.ask.provider(task.providerID, for: nil)
            if let modelID = task.modelID {
                return provider?.models.first { $0.id == modelID }?.title ?? modelID
            }
            return provider?.title ?? task.providerID
        }

        private func scheduleRow(_ task: OhmScheduledTask) -> some View {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: task.title).font(.headline).lineLimit(1)
                    HStack(spacing: 5) {
                        badge(scheduleSummary(task.schedule))
                        if let model = modelBadge(task) { badge(model) }
                        if task.gateCommand != nil { badge(String(localized: "Gate")) }
                        if task.notifyOnlyIfActionNeeded { badge(String(localized: "Quiet")) }
                        badge(status(task))
                    }
                    if let error = task.lastError {
                        Text(verbatim: error).font(.caption).foregroundStyle(OhmStatusTone.danger.color).lineLimit(2)
                    } else if let next = task.nextRunAt {
                        Text("Next \(next.formatted(date: .abbreviated, time: .shortened))").font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if task.schedule.webhook != nil {
                    Button {
                        let base = OhmScheduledWebhookServer.publicBase(publicBase) ?? funnelURL
                        if isTaskSpaceVisible(task), let url = scheduleStore?.webhookURL(for: task, publicBase: base) {
                            BrowserPageLinkClipboard.copy(browser.core.linkToCopy(url))
                        }
                    } label: {
                        Label("Copy Webhook URL", systemImage: "doc.on.doc")
                    }
                    .labelStyle(.iconOnly).help("Copy Webhook URL")
                }
                Button {
                    runSchedule(task)
                } label: {
                    Label("Run Now", systemImage: "play.fill")
                }
                .labelStyle(.iconOnly).help("Run Now")
                Menu {
                    Button {
                        editingSchedule = task
                    } label: {
                        Label("Edit…", systemImage: "pencil")
                    }.labelStyle(.titleAndIcon)
                    Button {
                        toggleSchedule(task)
                    } label: {
                        if task.enabled {
                            Label("Pause", systemImage: "pause")
                        } else {
                            Label("Resume", systemImage: "play")
                        }
                    }.labelStyle(.titleAndIcon)
                    Divider()
                    Button(role: .destructive) {
                        deleteSchedule(task)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }.labelStyle(.titleAndIcon)
                } label: {
                    Label("Task Actions", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().labelStyle(.iconOnly)
            }
            .padding(.vertical, 5).buttonStyle(.borderless)
        }

        private func runSchedule(_ task: OhmScheduledTask) {
            guard isTaskSpaceVisible(task), let store = scheduleStore else { return }
            Task {
                do {
                    try await store.runNow(
                        id: task.id, ownerThreadID: task.ownerThreadID, ownerSpaceID: task.ownerSpaceID)
                    refreshSchedules()
                } catch { scheduleError = error.localizedDescription }
            }
        }

        private func saveSchedule(_ draft: OhmScheduledTask, original: OhmScheduledTask?) throws {
            guard let ask = ohm?.activate().ask, let store = ask.scheduledTaskStore,
                isTaskSpaceVisible(draft), draft.ownerSpaceID.map(scheduleVisibilityKey.contains) == true,
                draft.gateCommand == nil || ask.permissions.dial != .look
            else { throw CocoaError(.fileWriteNoPermission) }
            if let original {
                try store.update(id: draft.id, ownerThreadID: draft.ownerThreadID, ownerSpaceID: draft.ownerSpaceID) {
                    current in
                    guard current == original else { throw CocoaError(.fileWriteFileExists) }
                    current = draft
                }
            } else {
                try ask.checkScheduledWake(draft, checkBusy: false)
                try store.create(draft)
            }
            refreshSchedules()
            editingSchedule = nil
        }

        private struct WebhookAccess: View {
            let server: OhmScheduledWebhookServer
            @Binding var base: String
            @State private var draft = ""
            @Binding var funnelURL: URL?
            @State private var enabled = false
            @State private var changing = true
            @State private var failure: String?
            @Environment(\.dismiss) private var dismiss

            var body: some View {
                VStack(alignment: .leading) {
                    Text("Webhook Access").font(.headline)
                    Form {
                        LabeledContent("Local server", value: server.localBaseURL.absoluteString)
                        TextField("Public HTTPS base URL", text: $draft, prompt: Text("https://relay.example.org"))
                        if !draft.isEmpty && OhmScheduledWebhookServer.publicBase(draft) == nil {
                            Text("Enter an HTTPS URL without credentials, a query or a fragment.").foregroundStyle(
                                OhmStatusTone.danger.color)
                        }
                        Toggle(
                            "Open webhooks to the internet with Tailscale",
                            isOn: Binding(get: { enabled }, set: change)
                        )
                        .disabled(changing)
                        if let funnelURL { Text(verbatim: funnelURL.absoluteString).textSelection(.enabled) }
                        Text("Anyone with a webhook link can send events. Verify signatures to confirm the sender.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        OrbitSettingsCaption(failure: failure)
                    }.formStyle(.grouped)
                    HStack {
                        Spacer()
                        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                        Button("Save URL") {
                            base = draft
                            dismiss()
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!draft.isEmpty && OhmScheduledWebhookServer.publicBase(draft) == nil)
                    }
                }
                .padding().frame(width: 490, height: 350)
                .task {
                    draft = base
                    await refresh()
                }
            }

            private func refresh() async {
                funnelURL = await server.detectedFunnel()
                enabled = await server.detectedFunnel(onPort: 10000) != nil
                changing = false
            }

            private func change(_ value: Bool) {
                changing = true
                failure = nil
                Task {
                    do { try await server.setFunnel(value) } catch {
                        failure = String(
                            localized: "Check that Tailscale is running and that nothing else uses port 10000.")
                    }
                    await refresh()
                }
            }
        }

        private struct ScheduleEditor: View {
            private enum Trigger { case interval, fixed, once, webhook }
            private let threads: [BrowserAskThread]
            private let ask: AskSessionStore?
            private let original: OhmScheduledTask?
            private let save: (OhmScheduledTask, OhmScheduledTask?) throws -> Void
            @State private var task: OhmScheduledTask
            @State private var trigger: Trigger
            @State private var seconds = 600
            @State private var date = Date().addingTimeInterval(3600)
            @State private var weekdays: [Int]?
            @State private var command: String
            @State private var signed: Bool
            @State private var header: String
            @State private var prefix: String
            @State private var secret = ""
            @State private var showsModels = false
            @State private var showsEffort = false
            @State private var failure: String?
            @Environment(\.dismiss) private var dismiss

            private var providers: [BrowserAskProvider] { ask?.providers(for: nil) ?? [] }
            private var selectedProvider: BrowserAskProvider? {
                task.providerID.flatMap { id in providers.first { $0.id == id } }
            }
            private var selectedModel: BrowserAskModel? {
                guard let modelID = task.modelID else { return nil }
                return selectedProvider?.models.first { $0.id == modelID }
            }
            private var defaultChoiceTitle: String {
                task.boundThreadID != nil ? String(localized: "Same as chat") : String(localized: "Default")
            }
            private var modelButtonTitle: String {
                if let model = selectedModel { return model.title }
                if let modelID = task.modelID { return modelID }
                if let provider = selectedProvider { return provider.title }
                if let providerID = task.providerID { return providerID }
                return defaultChoiceTitle
            }

            init(
                task: OhmScheduledTask, existing: Bool, threads: [BrowserAskThread], ask: AskSessionStore?,
                save: @escaping (OhmScheduledTask, OhmScheduledTask?) throws -> Void
            ) {
                self.threads = threads
                self.ask = ask
                original = existing ? task : nil
                self.save = save
                _task = State(initialValue: task)
                _command = State(initialValue: task.gateCommand ?? "")
                let signing = task.schedule.webhook?.signature
                _signed = State(initialValue: signing != nil)
                _header = State(initialValue: signing?.header ?? "X-Hub-Signature-256")
                _prefix = State(initialValue: signing?.prefix ?? "sha256=")
                switch task.schedule {
                case .interval(let every):
                    _trigger = State(initialValue: .interval)
                    _seconds = State(initialValue: every)
                case .fixedTime(let hour, let minute, let days):
                    _trigger = State(initialValue: .fixed)
                    _date = State(
                        initialValue: Calendar.current.date(from: DateComponents(hour: hour, minute: minute)) ?? Date())
                    _weekdays = State(initialValue: days)
                case .once(let runAt):
                    _trigger = State(initialValue: .once)
                    _date = State(initialValue: runAt)
                case .webhook: _trigger = State(initialValue: .webhook)
                }
            }

            var body: some View {
                VStack(alignment: .leading) {
                    Text(original == nil ? "New Scheduled Task" : "Edit Scheduled Task").font(.headline)
                    Form {
                        TextField("Title", text: $task.title)
                        TextField("Prompt", text: $task.prompt, axis: .vertical).lineLimit(2...5)
                        if original == nil && !threads.isEmpty {
                            Picker("Deliver to", selection: $task.boundThreadID) {
                                Text("New thread").tag(UUID?.none)
                                ForEach(threads) { Text(verbatim: $0.title).tag(Optional($0.id)) }
                            }
                            .onChange(of: task.boundThreadID) { _, id in
                                task.workspacePath = threads.first { $0.id == id }?.workspacePath
                                task.freshSession = id == nil
                                if id == nil { task.skipIfBusy = false }
                            }
                        }
                        LabeledContent("Model") {
                            HStack(spacing: 8) {
                                Button {
                                    showsModels.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        if let providerID = task.providerID {
                                            OrbitProviderIcon(
                                                providerID: providerID,
                                                fallbackSymbol: selectedProvider?.symbol ?? "sparkles")
                                        }
                                        Text(verbatim: modelButtonTitle)
                                    }
                                }
                                .ohmPopover(isPresented: $showsModels, arrowEdge: .bottom) {
                                    OrbitAskModelPicker(
                                        providers: providers,
                                        selectedProviderID: task.providerID,
                                        selectedModelID: task.modelID,
                                        onSelect: { provider, model in
                                            task.providerID = provider.id
                                            task.modelID = model.id
                                            task.effortID =
                                                ask?.effort(for: model, of: provider.id, on: nil)
                                                ?? model.defaultEffortID
                                        },
                                        onDismiss: { showsModels = false },
                                        defaultChoiceTitle: defaultChoiceTitle,
                                        onSelectDefault: {
                                            task.providerID = nil
                                            task.modelID = nil
                                            task.effortID = nil
                                        })
                                }
                                if let model = selectedModel, model.efforts.count > 1 {
                                    let activeEffort =
                                        model.efforts.first { $0.id == task.effortID } ?? model.efforts.first
                                    Button {
                                        showsEffort.toggle()
                                    } label: {
                                        Text(verbatim: activeEffort?.title ?? "")
                                    }
                                    .ohmPopover(isPresented: $showsEffort, arrowEdge: .bottom) {
                                        OrbitAskEffortPicker(
                                            efforts: model.efforts,
                                            selectedEffortID: activeEffort?.id,
                                            onSelect: { task.effortID = $0.id },
                                            onDismiss: { showsEffort = false })
                                    }
                                    .help("Change effort")
                                    .accessibilityLabel(Text("Effort: \(activeEffort?.title ?? "")"))
                                }
                            }
                        }
                        Section("Trigger") {
                            Picker("Trigger", selection: $trigger) {
                                Text("Interval").tag(Trigger.interval)
                                Text("Fixed Time").tag(Trigger.fixed)
                                Text("One-Shot").tag(Trigger.once)
                                Text("Webhook").tag(Trigger.webhook)
                            }.pickerStyle(.segmented).labelsHidden()
                            switch trigger {
                            case .interval: TextField("Every (seconds)", value: $seconds, format: .number)
                            case .fixed:
                                DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
                                if let weekdays, !weekdays.isEmpty {
                                    Text(
                                        verbatim: weekdays.map { Calendar.current.shortWeekdaySymbols[$0 - 1] }.joined(
                                            separator: ", "))
                                }
                            case .once: DatePicker("Run at", selection: $date)
                            case .webhook:
                                Toggle("Verify signature", isOn: $signed)
                                if signed {
                                    TextField("Signature header", text: $header)
                                    TextField("Prefix", text: $prefix)
                                    SecureField(
                                        "Signing secret", text: $secret,
                                        prompt: Text(task.schedule.webhook?.signature == nil ? "Required" : "Unchanged")
                                    )
                                }
                                let filters = task.schedule.webhook?.filters ?? []
                                LabeledContent(
                                    "Filters",
                                    value: filters.isEmpty
                                        ? String(localized: "None") : filters.map(\.path).joined(separator: ", "))
                            }
                        }
                        Section("Check Before Running") {
                            TextField("Command", text: $command, axis: .vertical).font(.body.monospaced()).lineLimit(
                                1...5)
                            if !command.isEmpty {
                                LabeledContent(
                                    "Run in",
                                    value: task.workspacePath ?? FileManager.default.homeDirectoryForCurrentUser.path)
                                Stepper(
                                    "Timeout \(task.gateTimeoutSeconds) seconds", value: $task.gateTimeoutSeconds,
                                    in: 1...120)
                            }
                            Toggle("Skip when thread is busy", isOn: $task.skipIfBusy).disabled(
                                task.boundThreadID == nil)
                            Toggle("Notify only if action needed", isOn: $task.notifyOnlyIfActionNeeded)
                        }
                    }.formStyle(.grouped)
                    OrbitSettingsCaption(failure: failure)
                    HStack {
                        Spacer()
                        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                        Button(command.isEmpty ? "Save" : "Approve Command and Save") { submit() }
                            .keyboardShortcut(.defaultAction)
                            .disabled(
                                task.title.isEmpty || task.prompt.isEmpty || (trigger == .interval && seconds < 60)
                                    || (trigger == .once && date <= Date())
                                    || (trigger == .webhook && signed
                                        && (header.isEmpty
                                            || (secret.isEmpty && task.schedule.webhook?.signature == nil)))
                            )
                    }
                }.padding().frame(width: 510, height: 550)
            }

            private func submit() {
                var draft = task
                draft.gateCommand = command.isEmpty ? nil : command
                switch trigger {
                case .interval: draft.schedule = .interval(everySeconds: seconds)
                case .fixed:
                    let calendar = Calendar.current
                    draft.schedule = .fixedTime(
                        hour: calendar.component(.hour, from: date), minute: calendar.component(.minute, from: date),
                        weekdays: weekdays)
                case .once:
                    draft.schedule = .once(runAt: date)
                    draft.enabled = true
                case .webhook:
                    var hook = task.schedule.webhook ?? OhmWebhookSchedule()
                    if !signed {
                        hook.signature = nil
                    } else if !secret.isEmpty {
                        hook.signature = .init(
                            header: header, encoding: hook.signature?.encoding ?? .hex, prefix: prefix, secret: secret)
                    } else {
                        hook.signature?.header = header
                        hook.signature?.prefix = prefix
                    }
                    draft.schedule = .webhook(hook)
                }
                do { try save(draft, original) } catch { failure = error.localizedDescription }
            }
        }

        private func scheduleSummary(_ schedule: OhmTaskSchedule) -> String {
            switch schedule {
            case .webhook: return String(localized: "Webhook")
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
            guard let store = scheduleStore else {
                scheduledTasks = []
                return
            }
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
                if revealsClankerMode || AgentTerminology.shared.clankerMode { clankerToggle }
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
                    Section(AgentTerminology.shared.title) { OrbitSettingsProgressRow("Starting Ohm intelligence…") }
                }
                if let memory = displayedMemory {
                    Section("Memory") {
                        memoryControls(memory)
                        if let failure = memory.failure {
                            Text(failure).font(.caption).foregroundStyle(OhmStatusTone.danger.color)
                        }
                    }
                }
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
        if memoryAccess.spaceID != nil, displayedMemory?.separateSpace == false {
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
        Button("Add") {
            let submitted = newNote
            let text = submitted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separate = memory.separateSpace, !text.isEmpty else { return }
            let scope = separate ? BrowserMemoryScope.space : newNoteScope
            mutate(memory) {
                if await memory.remember(text, scope: scope), newNote == submitted { newNote = "" }
            }
        }
        .disabled(
            newNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || memoryAccess.isPrivate
                || memory.separateSpace == nil)
    }

    private func memoryControls(_ memory: MemorySessionStore) -> some View {
        HStack(spacing: 8) {
            Button("Manage…") { showsMemory = true }
            if let summary = memory.summary {
                Text("\(summary.sharedNotes) shared · \(summary.spaceNotes) in space")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func memorySheet(_ memory: MemorySessionStore) -> some View {
        let host: UUID? = if case .linkedMac(let id) = memoryTarget { id } else { nil }
        let models = ohm?.intelligence?.ask.settingsSnapshot(for: host)?.titleModels ?? []
        return OrbitMemoryManagementSheet(memory: memory, models: models, linkedSpace: $linkedSpace) {
            proposalsSection(memory)
        } composer: {
            HStack {
                TextField("New Note", text: $newNote)
                newNoteScopePicker.labelsHidden().fixedSize()
                addNoteButton(memory).keyboardShortcut(.defaultAction)
            }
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

    private func loadMemory(for key: MemoryTaskKey) async {
        guard let intel = ohm?.activate() else { return }
        if loadedTarget != key.target {
            newNote = ""
            newNoteScope = .shared
            onlyShared = false
            linkedMemory = nil
            linkedSpace = nil
            loadedTarget = key.target
            if case .linkedMac(let id) = key.target {
                linkedMemory = MemorySessionStore(
                    backend: OhmLinkedMemoryBackend(bridge: intel.deviceLink.bridge, host: id),
                    linkedBridge: intel.deviceLink.bridge)
            }
        }
        guard let target = key.target else { return }
        guard let memory = target == .thisMac ? intel.memory : linkedMemory else { return }
        if memory.access != key.access {
            newNote = ""
            newNoteScope = .shared
            memory.access = key.access
        }
        guard !key.access.isPrivate, key == memoryTaskKey else { return }
        await memory.refresh()
        guard !Task.isCancelled, key == memoryTaskKey else { return }
        guard let summary = memory.summary, memory.failure == nil else {
            return
        }
        if key.access.isRemote, key.access.spaceID.flatMap({ summary.spaces[$0] }) == nil {
            onlyShared = summary.spaces.isEmpty
            linkedSpace = summary.spaces.keys.min { summary.spaces[$0, default: ""] < summary.spaces[$1, default: ""] }
            guard key == memoryTaskKey else { return }
        }
        if key.managing { await memory.loadManagedNotes() }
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
                Picker("Chat Rows", selection: $chatRowStyle) {
                    ForEach(AskChatRowStyle.all, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
                NavigationLink {
                    AgentActivitySettingsView()
                } label: {
                    Label("Live Activity", systemImage: "platter.filled.top.iphone")
                }
                if deviceLink.pairedMacs.isEmpty { Button("Open Devices Settings", action: onOpenDevices) }
            } header: {
                Group {
                    if AgentTerminology.shared.clankerMode {
                        Text(runsOnDevice ? "Clankers on This Device" : "Clankers on Your Mac")
                    } else {
                        Text(runsOnDevice ? "Agents on This Device" : "Agents on Your Mac")
                    }
                }
                .onTapGesture(count: 5) { revealsClankerMode = true }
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
                            AgentTerminology.shared.clankerMode ? "Clanker Permissions" : "Agent Permissions",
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
