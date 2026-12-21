import OhmCore
import SwiftUI

// MARK: - Devices (Device Link)

struct OrbitDevicesSettingsPane: View {
    // MARK: - Types

    private struct CloudSyncConfirmation: Equatable {
        enum Operation: Equatable {
            case replaceCloud(token: UUID)
            case replaceDevice(token: UUID)
            case pullFromICloud

            @MainActor
            func perform(on cloudSync: BrowserCloudSyncController) async {
                switch self {
                case .replaceCloud(let token): await cloudSync.resolveUsingThisDevice(matching: token)
                case .replaceDevice(let token): await cloudSync.resolveUsingICloud(matching: token)
                case .pullFromICloud: await cloudSync.pullFromICloud()
                }
            }
        }

        let title: LocalizedStringKey
        let message: LocalizedStringKey
        let confirmTitle: LocalizedStringKey
        let isDestructive: Bool
        let operation: Operation

        static func replaceCloud(token: UUID) -> Self {
            Self(
                title: "Replace the iCloud Copy?",
                message: "Replace Ohm’s iCloud data with the copy on this device.",
                confirmTitle: "Keep This Device",
                isDestructive: true,
                operation: .replaceCloud(token: token)
            )
        }

        static func replaceDevice(token: UUID) -> Self {
            Self(
                title: "Replace This Device’s Copy?",
                message: "Replace Ohm’s data on this device with the copy in iCloud.",
                confirmTitle: "Replace This Device",
                isDestructive: true,
                operation: .replaceDevice(token: token)
            )
        }

        static var pullFromICloud: Self {
            Self(
                title: "Pull from iCloud?",
                message: "Pull from iCloud to recover an incomplete download.",
                confirmTitle: "Pull from iCloud",
                isDestructive: false,
                operation: .pullFromICloud
            )
        }

        @MainActor
        func perform(on cloudSync: BrowserCloudSyncController) async {
            await operation.perform(on: cloudSync)
        }
    }

    // MARK: - Variables

    let ohm: OhmIntelligenceHost?

    @Environment(BrowserCloudSyncController.self) private var cloudSync: BrowserCloudSyncController?
    @Environment(\.colorScheme) private var colorScheme
    @State private var pairingNearbyMac: BrowserNearbyDevice?
    @State private var pairingCode = ""
    @State private var pendingRemoveDevice: BrowserLinkedDevice?
    @State private var pendingCloudSyncAction: CloudSyncConfirmation?
    @State private var inviteAccess: BrowserDeviceLinkAccess = .askAndTabs

    private var sanitizedPairingCode: String {
        pairingCode.filter(\.isNumber)
    }

    var body: some View {
        Form {
            if let cloudSync {
                cloudSyncSection(cloudSync)
            }

            if let deviceLink = ohm?.intelligence?.deviceLink {
                if deviceLink.canHost {
                    Section("Host on This Mac") {
                        Toggle(
                            "Allow Linked Devices",
                            isOn: Binding(
                                get: { deviceLink.isHosting },
                                set: { isOn in Task { await deviceLink.setHosting(isOn) } }
                            )
                        )
                        if deviceLink.isHosting {
                            if let tailscale = deviceLink.tailscaleEndpoint {
                                LabeledContent("Tailscale") {
                                    Text(
                                        deviceLink.listeningPort.map { "\(tailscale):\($0)" } ?? tailscale
                                    )
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                }
                            }
                            if let invite = deviceLink.invite {
                                LabeledContent("Pairing Code", value: invite.code)
                                LabeledContent("Access", value: invite.access.title)
                                LabeledContent("Expires") {
                                    Text(invite.expiresAt, style: .timer)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                HStack {
                                    Text(invite.url.absoluteString)
                                        .font(.caption.monospaced())
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Button("Copy Link") {
                                        OrbitSettingsPlatform.copyToPasteboard(invite.url.absoluteString)
                                    }
                                    Button("Cancel") {
                                        Task { await deviceLink.cancelPairing() }
                                    }
                                }
                            } else {
                                Picker("Invite Access", selection: $inviteAccess) {
                                    ForEach(BrowserDeviceLinkAccess.allCases) { access in
                                        Label(access.title, systemImage: access.symbol).tag(access)
                                    }
                                }
                                Button("Show Pairing Invite") {
                                    Task { await deviceLink.beginPairing(access: inviteAccess) }
                                }
                            }
                        }
                    }
                }

                Section {
                    Toggle(
                        "Sync Spaces & Tabs Over Device Link",
                        isOn: Binding(
                            get: { deviceLink.isPeerSyncEnabled },
                            set: { isOn in Task { await deviceLink.setPeerSyncEnabled(isOn) } }
                        )
                    )
                    if deviceLink.isPeerSyncEnabled {
                        if let tailscale = deviceLink.tailscaleEndpoint {
                            LabeledContent("Tailscale Node") {
                                Text(tailscale)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let summary = deviceLink.lastPeerSyncSummary {
                            LabeledContent("Last Peer Sync") {
                                Text(summary.syncedAt.formatted(date: .abbreviated, time: .shortened))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let error = deviceLink.lastPeerSyncError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        if !deviceLink.syncEligibleMacs.isEmpty {
                            Button(deviceLink.isSyncingPeers ? "Syncing…" : "Sync Now") {
                                Task { _ = await deviceLink.syncNow() }
                            }
                            .disabled(deviceLink.isSyncingPeers)
                        }
                    }
                } header: {
                    Text("Direct Sync (LAN & Tailscale)")
                } footer: {
                    Text(
                        "Syncs unlocked Spaces, folders, tabs, archived tabs, and history directly with approved devices over your local network or Tailscale. Private and protected Spaces never leave this device."
                    )
                }

                let pairedIDStrings = Set(deviceLink.paired.map { $0.id.uuidString.lowercased() })
                let unlinkedNearby = deviceLink.nearby.filter {
                    !pairedIDStrings.contains($0.id.lowercased())
                }
                Section {
                    if unlinkedNearby.isEmpty {
                        OrbitSettingsProgressRow("Looking for nearby Macs running Ohm…")
                    } else {
                        ForEach(unlinkedNearby) { mac in
                            HStack {
                                Label(mac.name, systemImage: mac.symbol)
                                Spacer()
                                Button("Connect") {
                                    pairingCode = ""
                                    pairingNearbyMac = mac
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(deviceLink.lifecycle == .linking)
                            }
                        }
                    }

                    HStack {
                        Text("Have an invite link?")
                            .foregroundStyle(.secondary)
                        Spacer()
                        PasteButton(payloadType: String.self) { items in
                            guard let raw = items.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                                !raw.isEmpty
                            else { return }
                            Task { _ = await deviceLink.link(using: raw) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(deviceLink.lifecycle == .linking)
                    }

                    if deviceLink.lifecycle == .linking {
                        OrbitSettingsProgressRow("Connecting…")
                    } else if case .failed(let message) = deviceLink.lifecycle {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Pair a Mac")
                } footer: {
                    #if os(iOS)
                        Text(
                            "On your Mac, open Ohm Settings → Devices, turn on Allow Linked Devices, and click Show Pairing Invite."
                        )
                    #endif
                }

                Section {
                    if deviceLink.paired.isEmpty {
                        Text("No linked devices")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(deviceLink.paired) { device in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(device.name, systemImage: device.symbol)
                                    if device.isReachable {
                                        Text("Online")
                                            .font(.caption)
                                            .foregroundStyle(OhmStatusTone.success.color)
                                    } else {
                                        Text(
                                            "Offline · Last seen \(device.lastSeenAt.formatted(.relative(presentation: .named)))"
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if deviceLink.isPeerSyncEnabled {
                                    Toggle(
                                        "Sync",
                                        isOn: Binding(
                                            get: { device.syncGranted },
                                            set: { granted in
                                                Task { await deviceLink.setSyncGranted(granted, for: device.id) }
                                            }
                                        )
                                    )
                                    #if os(macOS)
                                        .toggleStyle(.checkbox)
                                    #else
                                        .labelsHidden()
                                    #endif
                                }
                                if deviceLink.canHost {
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
                                        ForEach(BrowserDeviceLinkAccess.allCases) { access in
                                            Label(access.title, systemImage: access.symbol).tag(access)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)
                                    .fixedSize()
                                    .help("What \(device.name) can do on this Mac")
                                }
                                Button("Remove", role: .destructive) {
                                    pendingRemoveDevice = device
                                }
                                .buttonStyle(.borderless)
                            }
                            #if os(iOS)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("Remove", systemImage: "trash") {
                                        pendingRemoveDevice = device
                                    }
                                    .tint(.red)
                                }
                            #endif
                        }
                    }
                } header: {
                    Text("Linked Devices")
                } footer: {
                    if deviceLink.canHost {
                        Text(
                            "Tabs & Read Ask shares tabs and lets linked devices view Ask threads without running prompts. Run Ask & Tabs also lets them run Ask and approve actions on this Mac."
                        )
                    }
                }
            } else {
                Section("Devices") {
                    OrbitSettingsProgressRow("Starting Device Link…")
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $pairingNearbyMac) { mac in
            nearbyPairingSheet(for: mac)
        }
        .confirmationDialog(
            pendingCloudSyncAction?.title ?? "Confirm iCloud Sync",
            isPresented: .isPresent($pendingCloudSyncAction),
            titleVisibility: .visible
        ) {
            if let action = pendingCloudSyncAction {
                Button(action.confirmTitle, role: action.isDestructive ? .destructive : nil) {
                    pendingCloudSyncAction = nil
                    guard let cloudSync else { return }
                    Task { await action.perform(on: cloudSync) }
                }
            }
            Button("Cancel", role: .cancel) { pendingCloudSyncAction = nil }
        } message: {
            if let action = pendingCloudSyncAction {
                Text(action.message)
            }
        }
        .onChange(of: cloudSync?.reconciliationToken) { _, _ in
            pendingCloudSyncAction = nil
        }
        .onChange(of: cloudSync?.isEnabled) { _, _ in
            pendingCloudSyncAction = nil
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
                Text("Remove “\(device.name)” from your linked devices? You can pair it again later.")
            }
        }
        .task(id: ohm?.intelligence?.deviceLink.invite) {
            guard let invite = ohm?.intelligence?.deviceLink.invite else { return }
            let remaining = invite.expiresAt.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled,
                let deviceLink = ohm?.intelligence?.deviceLink,
                deviceLink.invite == invite
            else { return }
            await deviceLink.cancelPairing()
        }
        .task {
            let deviceLink = ohm?.activate().deviceLink
            deviceLink?.startBrowsingNearby()
        }
        .onDisappear {
            ohm?.intelligence?.deviceLink.stopBrowsingNearby()
        }
    }

    // MARK: - Actions - Sections

    @ViewBuilder
    private func cloudSyncSection(_ cloudSync: BrowserCloudSyncController) -> some View {
        Section("iCloud Sync") {
            Toggle(
                "Sync with iCloud",
                isOn: Binding(
                    get: { cloudSync.isEnabled },
                    set: { cloudSync.isEnabled = $0 }
                )
            )

            LabeledContent("Status") {
                Label(String(localized: cloudSync.phase.title), systemImage: cloudSync.phase.symbol)
                    .foregroundStyle(statusColor(for: cloudSync.phase.tone))
            }

            if let lastSuccessAt = cloudSync.lastSuccessAt {
                LabeledContent(
                    "Last Synced",
                    value: lastSuccessAt.formatted(date: .abbreviated, time: .shortened)
                )
            }

            if let errorDescription = cloudSync.errorDescription {
                Text(errorDescription)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if cloudSync.requiresAppUpdate {
                Label("Update Ohm to sync newer iCloud changes.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if cloudSync.cloudDataWasRemoved {
                Label("Ohm’s iCloud data was removed from another device.", systemImage: "icloud.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let conflict = cloudSync.conflict {
                Text(
                    "This device has ^[\(conflict.localSpaceCount) Space](inflect: true) (^[\(conflict.localRecordCount) item](inflect: true)) and iCloud has ^[\(conflict.cloudSpaceCount) Space](inflect: true) (^[\(conflict.cloudRecordCount) item](inflect: true))."
                )
                .font(.callout)
                .foregroundStyle(.secondary)

                Button("Keep This Device") {
                    pendingCloudSyncAction = .replaceCloud(token: cloudSync.reconciliationToken)
                }

                Button("Replace This Device with iCloud", role: .destructive) {
                    pendingCloudSyncAction = .replaceDevice(token: cloudSync.reconciliationToken)
                }
            } else if cloudSync.isEnabled {
                let isBusy = cloudSync.phase == .syncing || cloudSync.phase == .checking
                HStack {
                    Button("Sync Now") {
                        Task { await cloudSync.syncNow() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)

                    Button("Pull from iCloud…") {
                        pendingCloudSyncAction = .pullFromICloud
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBusy || cloudSync.phase.keepsCloudOutOfReach)
                }
            }
        }
    }

    private func statusColor(for tone: StatusTone?) -> Color {
        guard let tone else { return .secondary }
        let rgb = colorScheme == .dark ? tone.dark : tone.light
        return Color(
            .sRGB,
            red: Double(rgb.red) / 255,
            green: Double(rgb.green) / 255,
            blue: Double(rgb.blue) / 255
        )
    }

    @ViewBuilder
    private func nearbyPairingSheet(for mac: BrowserNearbyDevice) -> some View {
        let deviceLink = ohm?.intelligence?.deviceLink
        let isLinking = deviceLink?.lifecycle == .linking
        let submit = {
            guard let deviceLink, !isLinking, sanitizedPairingCode.count >= 6 else { return }
            let code = sanitizedPairingCode
            Task {
                if await deviceLink.link(nearby: mac.id, code: code) != nil {
                    pairingNearbyMac = nil
                }
            }
        }

        NavigationStack {
            Form {
                Section {
                    LabeledContent("Mac", value: mac.name)
                    TextField("6-digit code", text: $pairingCode)
                        .font(.title3.monospacedDigit())
                        #if os(iOS)
                            .keyboardType(.numberPad)
                        #endif
                        .disabled(isLinking)
                        .onSubmit(submit)
                } footer: {
                    Text("Enter the 6-digit pairing code shown on \(mac.name).")
                }

                if isLinking {
                    Section {
                        OrbitSettingsProgressRow("Connecting to \(mac.name)…")
                    }
                } else if case .failed(let message) = deviceLink?.lifecycle {
                    Section {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Connect to Mac")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        pairingNearbyMac = nil
                    }
                    .disabled(isLinking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect", action: submit)
                        .disabled(isLinking || sanitizedPairingCode.count < 6)
                }
            }
        }
        #if os(macOS)
            .frame(minWidth: 320, minHeight: 220)
        #endif
    }
}

// MARK: - Locked Space Section

struct OrbitSettingsLockedSpaceSection: View {
    // MARK: - Variables

    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    let description: LocalizedStringKey

    @State private var isUnlockingSpace = false

    var body: some View {
        Section("Locked Space") {
            let isUnlocking = isUnlockingSpace || spaceAccess.isAuthenticating(space)
            ContentUnavailableView {
                Label("Space Locked", systemImage: "lock.fill")
            } description: {
                Text(description)
            } actions: {
                Button(isUnlocking ? "Unlocking…" : "Unlock") {
                    guard !isUnlockingSpace, !spaceAccess.isAuthenticating(space) else { return }
                    isUnlockingSpace = true
                    Task {
                        defer { isUnlockingSpace = false }
                        _ = await spaceAccess.unlock(space)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isUnlocking)
            }
        }
    }
}

// MARK: - Privacy & Website Data

struct OrbitPrivacySettingsPane: View {
    private struct SpaceReloadKey: Hashable {
        let profileID: UUID?
        let isLocked: Bool
    }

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

    private var selectedSpace: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    var body: some View {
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
                    websiteDataSection
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            pendingClearData?.title ?? String(localized: "Clear Browsing Data?"),
            isPresented: .isPresent($pendingClearData),
            titleVisibility: .visible
        ) {
            if let confirmation = pendingClearData {
                Button(confirmation.confirmTitle, role: confirmation.isDestructive ? .destructive : nil) {
                    pendingClearData = nil
                    guard let clear = confirmation.intent as? ClearSpaceBrowsingData else { return }
                    Task { await clearData(clear) }
                }
            }
            Button("Cancel", role: .cancel) { pendingClearData = nil }
        } message: {
            if let confirmation = pendingClearData {
                Text(confirmation.message)
            }
        }
        .confirmationDialog(
            pendingWebsiteDataRemoval?.title ?? String(localized: "Remove All Website Data?"),
            isPresented: .isPresent($pendingWebsiteDataRemoval),
            titleVisibility: .visible
        ) {
            if let confirmation = pendingWebsiteDataRemoval {
                Button(confirmation.confirmTitle, role: confirmation.isDestructive ? .destructive : nil) {
                    pendingWebsiteDataRemoval = nil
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
            Button("Cancel", role: .cancel) { pendingWebsiteDataRemoval = nil }
        } message: {
            if let confirmation = pendingWebsiteDataRemoval {
                Text(confirmation.message)
            }
        }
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

    @ViewBuilder
    private func clearDataSection(for space: SpaceModel) -> some View {
        Section("Clear Browsing Data") {
            Picker("Time Range", selection: $range) {
                ForEach(BrowsingDataRange.all, id: \.self) { r in
                    Text(r.title).tag(r)
                }
            }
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
            HStack {
                if let clearOutcome {
                    Text(clearOutcome)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear Data", role: .destructive) {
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
                        ForEach(sites.prefix(40), id: \.site) { site in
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
                            guard let space = selectedSpace else { return }
                            pendingWebsiteDataRemoval = try? browser.core.query(
                                WebsiteDataRemoval(
                                    workspaceID: browser.family.workspaceID,
                                    spaceID: space.id,
                                    requestID: UUID()
                                )
                            )
                        }
                        .disabled(websiteData.isRemoving)
                    }
                } else {
                    ProgressView()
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
        await websiteData?.read()
    }
}
