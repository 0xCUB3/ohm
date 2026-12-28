import OhmCore
import SwiftUI

// MARK: - Devices

struct OrbitDevicesSettingsPane: View {
    // MARK: - Types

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

    // MARK: - Static Variables

    private static let deviceRowHeight: CGFloat = 48

    // MARK: - Variables

    let ohm: OhmIntelligenceHost?
    @Environment(BrowserSync.self) private var sync: BrowserSync?
    @State private var pendingRemoveDevice: BrowserLinkedDevice?
    @State private var confirmsSyncRestart = false
    @State private var pendingCopy: CloudCopyChoice?
    #if os(macOS)
        @State private var hasCopiedInvite = false
        @State private var permissionCheckToken = 0
        @State private var screenRecordingAllowed = true
        @State private var accessibilityAllowed = true
    #endif

    private var deviceLink: DeviceLinkSessionStore? { ohm?.intelligence?.deviceLink }

    private var isLinking: Binding<Bool> {
        Binding(
            get: { (deviceLink?.linking ?? .idle) != .idle },
            set: { if !$0 { deviceLink?.stopLinking() } })
    }

    // MARK: - Body

    var body: some View {
        content
            .sheet(isPresented: isLinking) {
                if let deviceLink { BrowserDeviceLinkingView(deviceLink: deviceLink) }
            }
            .confirmationDialog(
                pendingCopy?.title ?? "Keep What’s on This Device?", isPresented: .isPresent($pendingCopy),
                titleVisibility: .visible, presenting: pendingCopy
            ) { choice in
                Button("Replace", role: .destructive) { resolveCloudCopy(choice) }
            } message: {
                Text($0.message)
            }
            .onChange(of: sync?.cloud.reconciliationToken) { _, _ in pendingCopy = nil }
            .confirmationDialog(
                "Remove Linked Device?", isPresented: .isPresent($pendingRemoveDevice), titleVisibility: .visible
            ) {
                if let device = pendingRemoveDevice { Button("Remove", role: .destructive) { remove(device) } }
                Button("Cancel", role: .cancel) { pendingRemoveDevice = nil }
            } message: {
                if let device = pendingRemoveDevice {
                    Text(
                        "“\(device.name)” stops syncing with this device. Everything on both stays. You can connect it again later."
                    )
                }
            }
            .task { ohm?.activate() }
            .onDisappear { deviceLink?.stopLinking() }
    }

    #if os(macOS)
        private var content: some View {
            VStack(spacing: 0) {
                OrbitSettingsForm {
                    if let sync {
                        OrbitSettingsRow("Sync") {
                            Toggle("Sync with your other devices", isOn: isOn(sync))
                                .disabled(isSyncToggleDisabled(sync))
                        }
                        if let status = sync.state.text {
                            OrbitSettingsCaption(
                                Text(verbatim: status), underCheckbox: true, isError: sync.state.isStopped)
                        }
                        restartSyncButton(sync)
                        if sync.state == .needsYou(.chooseCopy) { HStack { copyButtons(sync.cloud) } }
                        VStack(alignment: .leading, spacing: 6) { corePartToggles(sync) }
                            .padding(.leading, OrbitSettingsMetrics.checkboxIndent)
                        OrbitSettingsCaption(
                            Text("Private windows, and what’s in a locked Space, stay on this Mac."),
                            underCheckbox: true)
                        OrbitSettingsRow("iCloud Keychain") {
                            Toggle("Passwords", isOn: Bindable(PasswordSync.shared).isOn)
                        }
                        .orbitSettingsGroup()
                    }
                    if let deviceLink {
                        if deviceLink.canHost {
                            OrbitSettingsRow("This Mac") {
                                Toggle(
                                    "Let other devices connect",
                                    isOn: deviceBinding(deviceLink.isHosting) { await deviceLink.setHosting($0) })
                            }
                            .orbitSettingsGroup()
                        }
                        OrbitSettingsCaption(failure: deviceLink.problem)
                    }
                }
                if let deviceLink {
                    deviceList(deviceLink).padding([.horizontal, .bottom], OrbitSettingsMetrics.margin)
                }
            }
        }

        private func deviceList(_ deviceLink: DeviceLinkSessionStore) -> some View {
            let empty: LocalizedStringResource? =
                deviceLink.paired.isEmpty
                ? (deviceLink.isHosting
                    ? "On another device, choose this Mac in Ohm Settings > Devices." : "No Linked Devices")
                : nil
            let listHeight: CGFloat =
                if deviceLink.paired.isEmpty {
                    110
                } else if deviceLink.canHost {
                    deviceLink.paired.count == 1 ? 204 : 332
                } else {
                    208
                }
            return VStack(alignment: .leading, spacing: OrbitSettingsMetrics.listSpacing) {
                List(deviceLink.paired) { linkedRow($0, over: deviceLink) }
                    .listStyle(.bordered).orbitSettingsList(empty: empty)
                    .frame(height: listHeight)
                HStack {
                    Button("Connect to a Mac…", action: deviceLink.startLinking)
                    if deviceLink.canHost, deviceLink.isHosting {
                        Button("Copy Invite Link") { Task { await copyInvite(from: deviceLink) } }
                            .disabled(hasCopiedInvite).help("For a device that isn’t nearby.")
                        if hasCopiedInvite {
                            OrbitSettingsCaption(Text("Copied. The link works once, for two minutes."))
                        }
                    }
                }
            }
        }

        private func copyInvite(from deviceLink: DeviceLinkSessionStore) async {
            guard let invite = await deviceLink.makeInvite() else { return }
            OrbitSettingsPlatform.copyToPasteboard(invite.url.absoluteString)
            hasCopiedInvite = true
            try? await Task.sleep(for: .seconds(invite.expiresAt.timeIntervalSinceNow))
            hasCopiedInvite = false
        }

        private func linkedRow(_ device: BrowserLinkedDevice, over deviceLink: DeviceLinkSessionStore) -> some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    deviceLabel(device, showsAccess: false)
                    Spacer()
                    Group {
                        syncButton
                        viewScreenButton(for: device)
                        Button("Remove…", role: .destructive) { pendingRemoveDevice = device }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                    }
                    .labelStyle(.titleOnly)
                }
                .frame(minHeight: Self.deviceRowHeight)
                if deviceLink.canHost {
                    Divider()
                    permissions(of: device, over: deviceLink)
                }
            }
            .padding(.vertical, deviceLink.canHost ? 8 : 0)
            .padding(.horizontal, deviceLink.canHost ? 4 : 0)
        }
    #else
        private var content: some View {
            Form {
                if let deviceLink {
                    Section {
                        ForEach(deviceLink.paired) { device in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    deviceLabel(device, showsAccess: false)
                                    Spacer()
                                    syncButton.buttonStyle(.borderless)
                                    viewScreenButton(for: device)
                                        .labelStyle(.titleOnly).buttonStyle(.bordered).buttonBorderShape(.capsule)
                                        .controlSize(.small)
                                    Menu("More", systemImage: "ellipsis") {
                                        removeDeviceButton(device, role: .destructive).labelStyle(.titleAndIcon)
                                    }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                                    .accessibilityLabel("Options for \(device.name)")
                                }
                                .frame(minHeight: Self.deviceRowHeight)
                                if deviceLink.canHost {
                                    Divider()
                                    permissions(of: device, over: deviceLink)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                removeDeviceButton(device).tint(OhmStatusTone.danger.color)
                            }
                            .contextMenu {
                                removeDeviceButton(device, role: .destructive).labelStyle(.titleAndIcon)
                            }
                        }
                        Button("Connect to a Mac", systemImage: "plus", action: deviceLink.startLinking)
                    } header: {
                        Text("Linked Devices")
                    } footer: {
                        if let problem = deviceLink.problem {
                            Text(verbatim: problem).foregroundStyle(OhmStatusTone.danger.color)
                        } else {
                            Text("A Mac you connect to can also run Agents for this device.")
                        }
                    }
                }
                if let sync {
                    Section {
                        Toggle("Sync", isOn: isOn(sync))
                            .disabled(isSyncToggleDisabled(sync))
                            .foregroundStyle(isSyncToggleDisabled(sync) ? .secondary : .primary)
                        restartSyncButton(sync)
                        if sync.state == .needsYou(.chooseCopy) { copyButtons(sync.cloud) }
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let status = sync.state.text {
                                Text(verbatim: status).foregroundStyle(
                                    sync.state.isStopped
                                        ? AnyShapeStyle(OhmStatusTone.danger.color) : AnyShapeStyle(.secondary))
                            }
                            if !sync.choice.syncs { Text("Keeps Ohm the same on your devices.") }
                        }
                    }
                    Section {
                        corePartToggles(sync)
                    } footer: {
                        Text("Private windows, and what’s in a locked Space, stay on this device.")
                    }
                    Section("iCloud Keychain") {
                        Toggle("Passwords", isOn: Bindable(PasswordSync.shared).isOn)
                    }
                }
            }
            .formStyle(.grouped)
        }

        private func removeDeviceButton(_ device: BrowserLinkedDevice, role: ButtonRole? = nil) -> some View {
            Button("Remove", systemImage: "trash", role: role) { pendingRemoveDevice = device }
        }
    #endif

    // MARK: - Actions - Shared

    /// What `device` may do on this device, shown inline instead of hidden in a menu.
    @ViewBuilder
    private func permissions(of device: BrowserLinkedDevice, over deviceLink: DeviceLinkSessionStore) -> some View {
        let runsAsk = device.access == .askAndTabs
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Text("Access")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Picker(
                    "Access",
                    selection: deviceBinding(device.access) { await deviceLink.setAccess($0, for: device.id) }
                ) {
                    ForEach(BrowserDeviceLinkAccess.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                #if os(macOS)
                    .pickerStyle(.segmented)
                    .fixedSize()
                #else
                    .pickerStyle(.menu)
                #endif
            }
            permissionToggle(
                "Allow Screen Sharing",
                subtitle: "View this Mac’s screen without asking each time.",
                symbol: "display",
                isOn: deviceBinding(runsAsk && device.allowsScreenSharing, current: device.allowsScreenSharing) {
                    let saved = await deviceLink.setAllowsScreenSharing($0, for: device.id)
                    #if os(macOS)
                        if saved, $0, !BrowserPermissionGuide.Permission.screenRecording.isAllowed() {
                            _ = await BrowserPermissionGuide.shared.grant(.screenRecording)
                            permissionCheckToken &+= 1
                        }
                    #endif
                }
            )
            .disabled(!runsAsk)
            if runsAsk && device.allowsScreenSharing {
                permissionToggle(
                    "Allow Remote Control",
                    subtitle: "Use this Mac’s mouse and keyboard without asking each time.",
                    symbol: "cursorarrow.motionlines",
                    isOn: deviceBinding(device.allowsScreenControl, current: device.allowsScreenControl) {
                        let saved = await deviceLink.setAllowsScreenControl($0, for: device.id)
                        #if os(macOS)
                            if saved, $0, !BrowserPermissionGuide.Permission.accessibility.isAllowed() {
                                _ = await BrowserPermissionGuide.shared.grant(.accessibility)
                                permissionCheckToken &+= 1
                            }
                        #endif
                    }
                )
                #if os(macOS)
                    if !screenRecordingAllowed {
                        screenSharePermissionRow(
                            "Screen Recording needed for displays and windows",
                            permission: .screenRecording)
                    }
                    if device.allowsScreenControl && !accessibilityAllowed {
                        screenSharePermissionRow(
                            "Accessibility needed for mouse and keyboard control",
                            permission: .accessibility)
                    }
                    Color.clear.frame(width: 0, height: 0)
                        .task(id: permissionCheckToken) {
                            let screen = await Task.detached(priority: .utility) {
                                BrowserPermissionGuide.Permission.screenRecording.isAllowed()
                            }.value
                            let access = await Task.detached(priority: .utility) {
                                BrowserPermissionGuide.Permission.accessibility.isAllowed()
                            }.value
                            screenRecordingAllowed = screen
                            accessibilityAllowed = access
                        }
                #endif
            }
            permissionToggle(
                "Allow Live Page",
                subtitle: "Agents can hand over the page or app they work in.",
                symbol: "macwindow.on.rectangle",
                isOn: deviceBinding(runsAsk && device.allowsRemoteTakeover, current: device.allowsRemoteTakeover) {
                    await deviceLink.setRemoteTakeover($0, for: device.id)
                }
            )
            .disabled(!runsAsk)
        }
        .labelStyle(.titleAndIcon)
    }

    private func permissionToggle(
        _ title: LocalizedStringKey, subtitle: LocalizedStringKey, symbol: String, isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                #if os(macOS)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                #endif
        }
    }

    #if os(macOS)
        private func screenSharePermissionRow(
            _ title: LocalizedStringKey, permission: BrowserPermissionGuide.Permission
        ) -> some View {
            HStack(alignment: .center, spacing: 12) {
                Label {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 12)
                Button("Allow…") {
                    Task {
                        _ = await BrowserPermissionGuide.shared.grant(permission)
                        permissionCheckToken &+= 1
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
    #endif

    private func deviceBinding<T: Equatable>(
        _ value: T, current: T? = nil, _ set: @escaping @MainActor (T) async -> Void
    ) -> Binding<T> {
        Binding(get: { value }, set: { next in if next != (current ?? value) { Task { await set(next) } } })
    }

    private func resolveCloudCopy(_ choice: CloudCopyChoice) {
        guard let cloud = sync?.cloud else { return }
        Task {
            if choice.usesCloud {
                await cloud.resolveUsingICloud(matching: choice.token)
            } else {
                await cloud.resolveUsingThisDevice(matching: choice.token)
            }
        }
    }

    private func remove(_ device: BrowserLinkedDevice) {
        pendingRemoveDevice = nil
        guard let deviceLink else { return }
        Task { await deviceLink.revoke(device.id) }
    }

    @ViewBuilder
    private func viewScreenButton(for device: BrowserLinkedDevice) -> some View {
        if device.isMac {
            OrbitViewScreenButton(macID: device.id, macName: device.name)
                .disabled(!device.isReachable)
                .accessibilityLabel(
                    device.isReachable
                        ? String(localized: "View \(device.name)’s Screen")
                        : String(localized: "\(device.name) is offline.")
                )
                .help(
                    device.isReachable
                        ? String(localized: "View Screen") : String(localized: "\(device.name) is offline."))
        }
    }

    /// The device's name over whether it is there and, on a Mac, what it may do here.
    private func deviceLabel(_ device: BrowserLinkedDevice, showsAccess: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: device.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: device.name).lineLimit(1)
                Group {
                    if showsAccess {
                        Text("\(presence(of: device)) · \(device.access.title)")
                    } else {
                        presence(of: device)
                    }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func presence(of device: BrowserLinkedDevice) -> Text {
        device.isConnected
            ? Text("Connected") : Text("Last seen \(device.lastSeenAt.formatted(.relative(presentation: .named)))")
    }

    @ViewBuilder private var syncButton: some View {
        if let sync, sync.choice == .withoutDevices { Button("Sync", action: sync.includeDevices) }
    }

    private func isUnpaired(_ sync: BrowserSync) -> Bool {
        sync.state == .needsYou(.linkDevice)
    }

    private func isSyncToggleDisabled(_ sync: BrowserSync) -> Bool {
        isUnpaired(sync) && !sync.choice.syncs
    }

    private func isOn(_ sync: BrowserSync) -> Binding<Bool> {
        Binding(get: { sync.choice.syncs }, set: sync.setOn)
    }

    /// Passwords go by iCloud Keychain in their own section, whether or not the rest syncs.
    @ViewBuilder private func corePartToggles(_ sync: BrowserSync) -> some View {
        partToggle(.spaces, sync)
        partToggle(.history, sync)
        partToggle(.adBlocker, sync)
        partToggle(.settings, sync)
    }

    private func partToggle(_ part: SyncPart, _ sync: BrowserSync) -> some View {
        let active = sync.choice.syncs && !isUnpaired(sync)
        let toggle = Toggle(
            String(localized: part.title),
            isOn: Binding(get: { active && !sync.partsKeptHere.contains(part) }, set: { sync.setSyncs(part, $0) })
        )
        .disabled(!active)
        #if os(macOS)
            return toggle
        #else
            return toggle.foregroundStyle(active ? .primary : .secondary)
        #endif
    }

    @ViewBuilder private func restartSyncButton(_ sync: BrowserSync) -> some View {
        if sync.state == .needsYou(.iCloudErased) {
            Button("Sync This Device Again") { confirmsSyncRestart = true }
                .confirmationDialog(
                    "Sync This Device Again?", isPresented: $confirmsSyncRestart, titleVisibility: .visible
                ) {
                    Button("Sync This Device Again") {
                        guard sync.state == .needsYou(.iCloudErased) else { return }
                        sync.cloud.isEnabled = false
                        sync.cloud.isEnabled = true
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Ohm will upload this device’s copy of your synced data to iCloud.")
                }
        }
    }

    @ViewBuilder private func copyButtons(_ cloud: BrowserCloudSyncController) -> some View {
        Button("Keep This Device") { pendingCopy = .init(usesCloud: false, token: cloud.reconciliationToken) }
        Button("Use iCloud") { pendingCopy = .init(usesCloud: true, token: cloud.reconciliationToken) }
    }
}

// MARK: - Locked Space Section

struct OrbitSettingsLockedSpaceSection: View {
    // MARK: - Variables

    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    let description: LocalizedStringKey

    // MARK: - Body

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
    // MARK: - Types

    private struct SpaceReloadKey: Hashable {
        let profileID: UUID?
        let isLocked: Bool
    }

    #if os(macOS)
        private enum Sheet: Identifiable {
            case clearing
            case websiteData
            case permissions
            var id: Self { self }
        }
    #endif

    // MARK: - Variables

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
    @State private var websiteQuery = ""
    #if os(macOS)
        @State private var sheet: Sheet?
        @State private var selectedSites: Set<String> = []
    #endif

    private var selectedSpace: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }
    private var reloadKey: SpaceReloadKey {
        .init(profileID: selectedSpace?.profileID, isLocked: selectedSpace.map(spaceAccess.isLocked) ?? false)
    }
    private var clearFailedMessage: String { String(localized: "Couldn’t clear everything") }

    // MARK: - Body

    var body: some View {
        content
            .onAppear { if selectedSpaceID == nil { selectedSpaceID = browser.selectedSpaceID } }
            .onChange(of: selectedSpace?.id) { clearOutcome = nil }
            .onChange(of: range) { clearOutcome = nil }
            .onChange(of: categories) { clearOutcome = nil }
            .task(id: reloadKey) { await reloadWebsiteData() }
    }

    #if os(macOS)
        private var content: some View {
            OrbitSettingsForm {
                OrbitSettingsSpacePopUp(spaces: browser.spaceModels, selection: $selectedSpaceID)
                if let space = selectedSpace {
                    if spaceAccess.isLocked(space) {
                        lockedSpaceSection(space)
                    } else {
                        OrbitSettingsRow("Browsing data") { Button("Clear Browsing Data…") { sheet = .clearing } }
                            .orbitSettingsGroup()
                        OrbitSettingsRow("Website data") { Button("Manage Website Data…") { sheet = .websiteData } }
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
                .disabled(isBusy || !sites.contains { selectedSites.contains($0.site) })
                Button("Remove All…", action: askToRemoveWebsiteData)
                    .disabled(isBusy || websiteData?.sites?.isEmpty != false)
            }
        }
    #else
        private var content: some View { confirmingClear(form) }

        private var form: some View {
            Form {
                OrbitSettingsSpacePickerSection(spaces: browser.spaceModels, selection: $selectedSpaceID)
                if let space = selectedSpace {
                    if spaceAccess.isLocked(space) {
                        lockedSpaceSection(space)
                    } else {
                        Section("Clear Browsing Data") {
                            Picker("Time Range", selection: $range) { rangeOptions }
                            categoryToggles
                            HStack {
                                if isClearing { ProgressView().controlSize(.small) }
                                if let clearOutcome { Text(clearOutcome).font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                Button("Clear Data", role: .destructive) { askToClear(space) }
                                    .disabled(categories.isEmpty || isClearing)
                            }
                        }
                        OrbitMobileWebsitePermissions(core: browser.core, space: space)
                        Section {
                            NavigationLink {
                                confirmingWebsiteDataRemoval(websiteDataList(for: space))
                            } label: {
                                Label("Website Data", systemImage: "externaldrive")
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }

        private func websiteDataList(for space: SpaceModel) -> some View {
            List {
                if spaceAccess.isLocked(space) {
                    lockedSpaceSection(space)
                } else if let websiteData, websiteData.profileID == space.profileID, websiteData.sites != nil {
                    let sites = websiteData.sites(matching: websiteQuery)
                    if sites.isEmpty {
                        if websiteData.sites?.isEmpty == true {
                            ContentUnavailableView("No Website Data", systemImage: "externaldrive")
                        } else {
                            ContentUnavailableView.search(text: websiteQuery)
                        }
                    } else {
                        ForEach(sites, id: \.site) { site in
                            Text(verbatim: site.site)
                                .swipeActions(allowsFullSwipe: false) {
                                    Button("Remove", systemImage: "trash", role: .destructive) {
                                        Task { await websiteData.remove([site]) }
                                    }
                                }
                        }
                        if websiteQuery.isEmpty {
                            Section {
                                Button("Remove All Website Data", role: .destructive, action: askToRemoveWebsiteData)
                            }
                        }
                    }
                }
            }
            .disabled(websiteData?.isRemoving == true)
            .overlay {
                if !spaceAccess.isLocked(space), websiteData?.sites == nil || websiteData?.isRemoving == true {
                    ProgressView()
                }
            }
            .navigationTitle("Website Data")
            .searchable(text: $websiteQuery)
            .onDisappear { websiteQuery = "" }
        }
    #endif

    // MARK: - Actions - Shared Rows

    private func lockedSpaceSection(_ space: SpaceModel) -> some View {
        OrbitSettingsLockedSpaceSection(
            space: space, spaceAccess: spaceAccess,
            description: "Unlock \(space.settings.name) to view or clear browsing data."
        )
        .id(space.id)
    }

    private var rangeOptions: some View { ForEach(BrowsingDataRange.all, id: \.self) { Text($0.title).tag($0) } }

    private var categoryToggles: some View {
        ForEach(BrowsingDataCategory.all, id: \.self) { category in
            Toggle(
                isOn: Binding(
                    get: { categories.contains(category) },
                    set: { if $0 { categories.insert(category) } else { categories.remove(category) } })
            ) { Text(category.title) }
        }
    }

    // MARK: - Actions - Clearing

    private func reloadWebsiteData() async {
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
            core: browser.core, profileID: space.profileID, ephemeral: browser.isPrivateBrowsing)
        websiteData = list
        await list.read()
    }

    private func askToClear(_ space: SpaceModel) {
        let chosen = BrowsingDataCategory.all.filter(categories.contains)
        guard !chosen.isEmpty, !isClearing else { return }
        do {
            pendingClearData = try browser.core.query(
                BrowsingDataClearing(
                    workspaceID: browser.family.workspaceID, spaceID: space.id,
                    requestID: UUID(), range: range, categories: chosen))
            clearOutcome = nil
        } catch {
            clearOutcome = clearFailedMessage
        }
    }

    private func askToRemoveWebsiteData() {
        guard let space = selectedSpace else { return }
        pendingWebsiteDataRemoval = try? browser.core.query(
            WebsiteDataRemoval(workspaceID: browser.family.workspaceID, spaceID: space.id, requestID: UUID()))
    }

    private func confirmingClear(_ choices: some View) -> some View {
        choices.confirms($pendingClearData) { confirmation in
            guard let clear = confirmation.intent as? ClearSpaceBrowsingData else { return }
            Task { await clearData(clear) }
        }
    }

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
            clearOutcome = clearFailedMessage
            return
        }
        let erased = await browser.core.deleteData(clear) { error in
            if let failed = error.saveFailed {
                browser.localSyncErrorDescription = CoreState.description(of: failed.reason)
            }
        }
        if selectedSpace?.id == clear.spaceID, range == clear.range, categories == Set(clear.categories) {
            clearOutcome = erased ? String(localized: "Cleared") : clearFailedMessage
        }
        #if os(macOS)
            if erased { sheet = nil }
        #endif
        await websiteData?.read()
    }
}
