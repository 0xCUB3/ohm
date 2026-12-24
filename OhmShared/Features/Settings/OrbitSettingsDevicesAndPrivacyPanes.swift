import OhmCore
import SwiftUI

// MARK: - Devices

struct OrbitDevicesSettingsPane: View {
    // MARK: - Types

    /// Which copy stays after the iCloud account changed, before the person is sure.
    private struct CloudCopyChoice {
        let usesCloud: Bool
        let token: UUID

        var title: LocalizedStringKey { usesCloud ? "Use What’s in iCloud?" : "Keep What’s on This Device?" }
        var message: LocalizedStringKey {
            usesCloud
                ? "This replaces Ohm’s Spaces, tabs and history on this device."
                : "This replaces Ohm’s Spaces, tabs and history in iCloud, on every device that syncs with it."
        }
    }

    // MARK: - Variables

    let ohm: OhmIntelligenceHost?

    @Environment(BrowserSync.self) private var sync: BrowserSync?
    @State private var pendingRemoveDevice: BrowserLinkedDevice?
    @State private var pendingCopy: CloudCopyChoice?
    #if os(macOS)
        @State private var hasCopiedInvite = false
    #endif

    private var isLinking: Binding<Bool> {
        Binding(
            get: { (ohm?.intelligence?.deviceLink.linking ?? .idle) != .idle },
            set: { if !$0 { ohm?.intelligence?.deviceLink.stopLinking() } })
    }

    var body: some View {
        content
            .sheet(isPresented: isLinking) {
                if let deviceLink = ohm?.intelligence?.deviceLink { BrowserDeviceLinkingView(deviceLink: deviceLink) }
            }
            .confirmationDialog(
                pendingCopy?.title ?? "Keep What’s on This Device?",
                isPresented: .isPresent($pendingCopy),
                titleVisibility: .visible,
                presenting: pendingCopy
            ) { choice in
                Button("Replace", role: .destructive) {
                    guard let cloud = sync?.cloud else { return }
                    Task {
                        if choice.usesCloud {
                            await cloud.resolveUsingICloud(matching: choice.token)
                        } else {
                            await cloud.resolveUsingThisDevice(matching: choice.token)
                        }
                    }
                }
            } message: { choice in
                Text(choice.message)
            }
            .onChange(of: sync?.cloud.reconciliationToken) { _, _ in
                pendingCopy = nil
            }
            .confirmationDialog(
                "Remove Linked Device?",
                isPresented: .isPresent($pendingRemoveDevice),
                titleVisibility: .visible
            ) {
                if let device = pendingRemoveDevice {
                    Button("Remove", role: .destructive) {
                        pendingRemoveDevice = nil
                        guard let deviceLink = ohm?.intelligence?.deviceLink else { return }
                        Task { await deviceLink.revoke(device.id) }
                    }
                }
                Button("Cancel", role: .cancel) { pendingRemoveDevice = nil }
            } message: {
                if let device = pendingRemoveDevice {
                    Text(
                        "“\(device.name)” stops syncing with this device. Everything on both stays. You can connect it again later."
                    )
                }
            }
            .task {
                ohm?.activate()
            }
            .onDisappear {
                ohm?.intelligence?.deviceLink.stopLinking()
            }
    }

    #if os(macOS)
        private var content: some View {
            VStack(spacing: 0) {
                OrbitSettingsForm {
                    if let sync {
                        OrbitSettingsRow("Sync") {
                            Toggle("Sync with your other devices", isOn: isOn(sync))
                        }
                        if let status = sync.state.text {
                            OrbitSettingsCaption(
                                Text(verbatim: status), underCheckbox: true, isError: sync.state.isStopped)
                        }
                        if sync.state == .needsYou(.chooseCopy) { HStack { copyButtons(sync.cloud) } }
                        VStack(alignment: .leading, spacing: 6) { partToggles(sync) }
                            .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                        OrbitSettingsCaption(
                            Text("Private windows, and what’s in a locked Space, stay on this Mac."),
                            underCheckbox: true)
                    }
                    if let deviceLink = ohm?.intelligence?.deviceLink {
                        if deviceLink.canHost {
                            OrbitSettingsRow("This Mac") {
                                Toggle("Let other devices connect", isOn: allowsDevices(deviceLink))
                            }
                            .orbitSettingsGroup()
                        }
                        OrbitSettingsCaption(failure: deviceLink.problem)
                    }
                }
                if let deviceLink = ohm?.intelligence?.deviceLink {
                    deviceList(deviceLink)
                        .padding([.horizontal, .bottom], OrbitSettingsMetrics.margin)
                }
            }
        }

        private func deviceList(_ deviceLink: DeviceLinkSessionStore) -> some View {
            VStack(alignment: .leading, spacing: OrbitSettingsMetrics.listSpacing) {
                List(deviceLink.paired) { linkedRow($0, over: deviceLink) }
                    .listStyle(.bordered)
                    .orbitSettingsList(empty: deviceLink.paired.isEmpty ? emptyList(deviceLink) : nil)
                    .frame(height: 150)
                HStack {
                    Button("Connect to a Mac…", action: deviceLink.startLinking)
                    if deviceLink.canHost, deviceLink.isHosting {
                        Button("Copy Invite Link") { Task { await copyInvite(from: deviceLink) } }
                            .disabled(hasCopiedInvite)
                            .help("For a device that isn’t nearby.")
                        if hasCopiedInvite {
                            OrbitSettingsCaption(Text("Copied. The link works once, for two minutes."))
                        }
                    }
                }
            }
        }

        private func emptyList(_ deviceLink: DeviceLinkSessionStore) -> LocalizedStringResource {
            deviceLink.isHosting
                ? "On another device, choose this Mac in Ohm Settings > Devices." : "No Linked Devices"
        }

        private func copyInvite(from deviceLink: DeviceLinkSessionStore) async {
            guard let invite = await deviceLink.makeInvite() else { return }
            OrbitSettingsPlatform.copyToPasteboard(invite.url.absoluteString)
            hasCopiedInvite = true
            try? await Task.sleep(for: .seconds(invite.expiresAt.timeIntervalSinceNow))
            hasCopiedInvite = false
        }

        private func linkedRow(_ device: BrowserLinkedDevice, over deviceLink: DeviceLinkSessionStore) -> some View {
            HStack {
                Label(device.name, systemImage: device.symbol)
                presence(of: device).foregroundStyle(.secondary)
                Spacer()
                syncButton
                if deviceLink.canHost {
                    Toggle(
                        "Live Page",
                        isOn: Binding(
                            get: { device.access == .askAndTabs && device.allowsRemoteTakeover },
                            set: { allowed in
                                guard allowed != device.allowsRemoteTakeover else { return }
                                Task { await deviceLink.setRemoteTakeover(allowed, for: device.id) }
                            }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .disabled(device.access != .askAndTabs)
                    .help("Let \(device.name) view and interact with live pages and app windows during Ask handoff")
                    Picker(
                        "Access",
                        selection: Binding(
                            get: { device.access },
                            set: { access in
                                guard access != device.access else { return }
                                Task { await deviceLink.setAccess(access, for: device.id) }
                            }
                        )
                    ) {
                        ForEach(BrowserDeviceLinkAccess.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("What \(device.name) can do on this Mac")
                }
                Button("Remove…") { pendingRemoveDevice = device }
            }
        }
    #else
        private var content: some View {
            Form {
                if let sync {
                    Section {
                        Toggle("Sync", isOn: isOn(sync))
                        if sync.state == .needsYou(.chooseCopy) { copyButtons(sync.cloud) }
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let status = sync.state.text {
                                if sync.state.isStopped {
                                    Text(verbatim: status).foregroundStyle(.red)
                                } else {
                                    Text(verbatim: status)
                                }
                            }
                            if !sync.choice.syncs { Text("Keeps Ohm the same on your devices.") }
                        }
                    }
                    Section {
                        partToggles(sync)
                    } footer: {
                        Text("Private windows, and what’s in a locked Space, stay on this device.")
                    }
                }
                if let deviceLink = ohm?.intelligence?.deviceLink {
                    Section {
                        ForEach(deviceLink.paired) { device in
                            HStack {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: device.name)
                                        presence(of: device).font(.caption).foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: device.symbol)
                                }
                                Spacer()
                                syncButton.buttonStyle(.borderless)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Remove", systemImage: "trash") { pendingRemoveDevice = device }
                                    .tint(.red)
                            }
                            .contextMenu {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    pendingRemoveDevice = device
                                }
                            }
                        }
                        Button("Connect to a Mac", systemImage: "plus", action: deviceLink.startLinking)
                    } header: {
                        Text("Linked Devices")
                    } footer: {
                        if let problem = deviceLink.problem {
                            Text(verbatim: problem).foregroundStyle(.red)
                        } else {
                            Text("A Mac you connect to can also run Ask for this device.")
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    #endif

    // MARK: - Actions - Rows

    private func presence(of device: BrowserLinkedDevice) -> Text {
        device.isConnected
            ? Text("Connected") : Text("Last seen \(device.lastSeenAt.formatted(.relative(presentation: .named)))")
    }

    /// Takes linked devices into sync, for someone who had left them out when
    /// they had a switch of their own.
    @ViewBuilder
    private var syncButton: some View {
        if let sync, sync.choice == .withoutDevices { Button("Sync", action: sync.includeDevices) }
    }

    // MARK: - Actions - Bindings

    private func isOn(_ sync: BrowserSync) -> Binding<Bool> {
        Binding(get: { sync.choice.syncs }, set: { sync.setOn($0) })
    }

    #if os(macOS)
        private func allowsDevices(_ deviceLink: DeviceLinkSessionStore) -> Binding<Bool> {
            Binding(get: { deviceLink.isHosting }, set: { isOn in Task { await deviceLink.setHosting(isOn) } })
        }
    #endif

    // MARK: - Actions - Sections

    /// What syncs on this device, one switch for each part. Passwords go by
    /// iCloud Keychain, whether or not the rest syncs.
    @ViewBuilder
    private func partToggles(_ sync: BrowserSync) -> some View {
        ForEach([SyncPart.spaces, .history], id: \.self) { partToggle($0, sync) }
        Toggle("Passwords", isOn: Bindable(PasswordSync.shared).isOn)
        ForEach([SyncPart.adBlocker, .settings], id: \.self) { partToggle($0, sync) }
    }

    private func partToggle(_ part: SyncPart, _ sync: BrowserSync) -> some View {
        Toggle(
            String(localized: part.title),
            isOn: Binding(get: { !sync.partsKeptHere.contains(part) }, set: { sync.setSyncs(part, $0) })
        )
        .disabled(!sync.choice.syncs)
    }

    /// The one question iCloud sync asks, after the signed-in account changed.
    @ViewBuilder
    private func copyButtons(_ cloud: BrowserCloudSyncController) -> some View {
        Button("Keep This Device") {
            pendingCopy = CloudCopyChoice(usesCloud: false, token: cloud.reconciliationToken)
        }
        Button("Use iCloud") {
            pendingCopy = CloudCopyChoice(usesCloud: true, token: cloud.reconciliationToken)
        }
    }
}

// MARK: - Locked Space Section

struct OrbitSettingsLockedSpaceSection: View {
    // MARK: - Variables

    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    let description: LocalizedStringKey

    #if os(macOS)
        var body: some View {
            Text(description)
            SpaceUnlockButton(space: space, access: spaceAccess)
        }
    #else
        var body: some View {
            Section("Locked Space") {
                ContentUnavailableView {
                    Label("Space Locked", systemImage: "lock.fill")
                } description: {
                    Text(description)
                } actions: {
                    SpaceUnlockButton(space: space, access: spaceAccess).buttonStyle(.borderedProminent)
                }
            }
        }
    #endif
}

// MARK: - Privacy & Website Data

struct OrbitPrivacySettingsPane: View {
    private struct SpaceReloadKey: Hashable {
        let profileID: UUID?
        let isLocked: Bool
    }

    #if os(macOS)
        private enum Sheet: Identifiable {
            case clearing, websiteData, permissions

            var id: Self { self }
        }
    #endif

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController

    @State private var selectedSpaceID: UUID?
    @State private var range = BrowsingDataRange.lastHour
    @State private var categories = Set(BrowsingDataCategory.all)
    @State private var isClearing = false
    @State private var clearOutcome: String?
    @State private var websiteData: BrowserWebsiteDataList?
    @State private var pendingClearData: SettingsConfirmedCommit?
    @State private var pendingWebsiteDataRemoval: SettingsConfirmedCommit?
    #if os(macOS)
        @State private var sheet: Sheet?
        @State private var websiteQuery = ""
        @State private var selectedSites: Set<String> = []
    #endif

    private var selectedSpace: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    var body: some View {
        content
            .onAppear {
                if selectedSpaceID == nil { selectedSpaceID = browser.selectedSpaceID }
            }
            .task(
                id: SpaceReloadKey(
                    profileID: selectedSpace?.profileID,
                    isLocked: selectedSpace.map { spaceAccess.isLocked($0) } ?? false
                )
            ) {
                guard let space = selectedSpace, !spaceAccess.isLocked(space) else {
                    websiteData = nil
                    pendingClearData = nil
                    pendingWebsiteDataRemoval = nil
                    #if os(macOS)
                        sheet = nil
                    #endif
                    return
                }
                let list = BrowserWebsiteDataList(
                    core: browser.core,
                    profileID: space.profileID,
                    ephemeral: browser.isPrivateBrowsing
                )
                websiteData = list
                await list.read()
            }
    }

    #if os(macOS)
        private var content: some View {
            OrbitSettingsForm {
                OrbitSettingsSpacePopUp(spaces: browser.spaceModels, selection: $selectedSpaceID)
                if let space = selectedSpace {
                    if spaceAccess.isLocked(space) {
                        OrbitSettingsLockedSpaceSection(
                            space: space,
                            spaceAccess: spaceAccess,
                            description: "Unlock \(space.settings.name) to view or clear browsing data."
                        )
                        .id(space.id)
                    } else {
                        OrbitSettingsRow("Browsing data") {
                            Button("Clear Browsing Data…") { sheet = .clearing }
                        }
                        .orbitSettingsGroup()
                        OrbitSettingsRow("Website data") {
                            Button("Manage Website Data…") { sheet = .websiteData }
                        }
                        OrbitSettingsRow("Website permissions") {
                            Button("Manage Website Permissions…") { sheet = .permissions }
                        }
                    }
                }
            }
            .sheet(item: $sheet) { sheet in
                if let space = selectedSpace {
                    switch sheet {
                    case .clearing: confirmingClear(clearingSheet(for: space))
                    case .websiteData: confirmingWebsiteDataRemoval(websiteDataSheet)
                    case .permissions: OrbitWebsitePermissionsSheet(core: browser.core, space: space)
                    }
                }
            }
        }

        private func clearingSheet(for space: SpaceModel) -> some View {
            OrbitSettingsFormSheet(
                title: "Clear Data…", isReady: !categories.isEmpty && !isClearing, action: { askToClear(space) }
            ) {
                OrbitSettingsPopUp("Clear", selection: $range, width: 200) { rangeOptions }
                categoryToggles
                OrbitSettingsCaption(failure: clearOutcome)
            }
            .onAppear { clearOutcome = nil }
        }

        private var websiteDataSheet: some View {
            let sites = websiteData?.sites(matching: websiteQuery) ?? []
            let isBusy = websiteData?.isRemoving != false
            return OrbitSettingsSheet {
                OrbitSettingsSearchField(text: $websiteQuery)
                List(sites, id: \.site, selection: $selectedSites) { Text(verbatim: $0.site) }
                    .overlay { if websiteData?.sites == nil { ProgressView() } }
                    .orbitSettingsList(empty: websiteData?.sites?.isEmpty == true ? "No Website Data" : nil)
            } actions: {
                Button("Remove") {
                    Task { await websiteData?.remove(sites.filter { selectedSites.contains($0.site) }) }
                }
                .disabled(isBusy || selectedSites.isDisjoint(with: sites.map(\.site)))
                Button("Remove All…", action: askToRemoveWebsiteData)
                    .disabled(isBusy || websiteData?.sites?.isEmpty != false)
            }
        }
    #else
        private var content: some View {
            confirmingClear(confirmingWebsiteDataRemoval(form))
        }

        private var form: some View {
            Form {
                OrbitSettingsSpacePickerSection(spaces: browser.spaceModels, selection: $selectedSpaceID)

                if let space = selectedSpace {
                    if spaceAccess.isLocked(space) {
                        OrbitSettingsLockedSpaceSection(
                            space: space,
                            spaceAccess: spaceAccess,
                            description: "Unlock \(space.settings.name) to view or clear browsing data."
                        )
                        .id(space.id)
                    } else {
                        clearDataSection(for: space)
                        OrbitMobileWebsitePermissions(core: browser.core, space: space)
                        websiteDataSection
                    }
                }
            }
            .formStyle(.grouped)
        }

        @ViewBuilder
        private func clearDataSection(for space: SpaceModel) -> some View {
            Section("Clear Browsing Data") {
                Picker("Time Range", selection: $range) {
                    rangeOptions
                }
                categoryToggles
                HStack {
                    if let clearOutcome {
                        Text(clearOutcome)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear Data", role: .destructive) {
                        askToClear(space)
                    }
                    .disabled(categories.isEmpty || isClearing)
                }
            }
        }

        @ViewBuilder
        private var websiteDataSection: some View {
            Section("Website Data") {
                if let websiteData {
                    if let sites = websiteData.sites {
                        if sites.isEmpty {
                            Text("No stored website data")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(sites, id: \.site) { site in
                                HStack {
                                    Text(site.site)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("Remove", role: .destructive) {
                                        Task { await websiteData.remove([site]) }
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            Button("Remove All Website Data", role: .destructive) {
                                askToRemoveWebsiteData()
                            }
                            .disabled(websiteData.isRemoving)
                        }
                    } else {
                        ProgressView()
                    }
                }
            }
        }
    #endif

    // MARK: - Actions - Shared Rows

    private var rangeOptions: some View {
        ForEach(BrowsingDataRange.all, id: \.self) { Text($0.title).tag($0) }
    }

    private var categoryToggles: some View {
        ForEach(BrowsingDataCategory.all, id: \.self) { category in
            Toggle(
                isOn: Binding(
                    get: { categories.contains(category) },
                    set: { isOn in
                        if isOn { categories.insert(category) } else { categories.remove(category) }
                    }
                )
            ) {
                Text(category.title)
            }
        }
    }

    // MARK: - Actions - Clearing

    private func askToClear(_ space: SpaceModel) {
        let chosen = BrowsingDataCategory.all.filter(categories.contains)
        guard !chosen.isEmpty, !isClearing else { return }
        do {
            pendingClearData = try browser.core.query(
                BrowsingDataClearing(
                    workspaceID: browser.family.workspaceID,
                    spaceID: space.id,
                    requestID: UUID(),
                    range: range,
                    categories: chosen
                )
            )
            clearOutcome = nil
        } catch {
            clearOutcome = String(localized: "Couldn’t clear everything")
        }
    }

    private func askToRemoveWebsiteData() {
        guard let space = selectedSpace else { return }
        pendingWebsiteDataRemoval = try? browser.core.query(
            WebsiteDataRemoval(
                workspaceID: browser.family.workspaceID,
                spaceID: space.id,
                requestID: UUID()
            )
        )
    }

    /// Asks before clearing browsing data, over whatever chose what to clear.
    private func confirmingClear(_ choices: some View) -> some View {
        choices.confirms($pendingClearData) { confirmation in
            guard let clear = confirmation.intent as? ClearSpaceBrowsingData else { return }
            Task { await clearData(clear) }
        }
    }

    /// Asks before removing every site's data, over whatever lists the sites.
    private func confirmingWebsiteDataRemoval(_ sites: some View) -> some View {
        sites.confirms($pendingWebsiteDataRemoval) { confirmation in
            guard let delete = confirmation.intent as? DeleteBrowsingData else { return }
            Task {
                if let list = websiteData, list.profileID == delete.profileID {
                    await list.removeAll(delete)
                } else {
                    _ = await browser.core.deleteData(delete)
                    await websiteData?.read()
                }
            }
        }
    }

    private func clearData(_ clear: ClearSpaceBrowsingData) async {
        guard !isClearing else { return }
        isClearing = true
        defer { isClearing = false }
        guard let space = browser.spaceModel(clear.spaceID), !spaceAccess.isLocked(space) else {
            clearOutcome = String(localized: "Couldn’t clear everything")
            return
        }
        let erased = await browser.core.deleteData(clear) { error in
            if let failed = error.saveFailed {
                browser.localSyncErrorDescription = CoreState.description(of: failed.reason)
            }
        }
        clearOutcome = erased ? String(localized: "Cleared") : String(localized: "Couldn’t clear everything")
        #if os(macOS)
            if erased { sheet = nil }
        #endif
        await websiteData?.read()
    }
}
