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
    #if os(iOS)
        @Environment(\.colorScheme) private var colorScheme
    #endif
    @State private var pairingNearbyMac: BrowserNearbyDevice?
    /// Whether the person asked to look for Macs nearby. Looking makes the
    /// system ask for local network access, so nothing looks before they do.
    @State private var looksNearby = false
    @State private var pairingCode = ""
    @State private var pendingRemoveDevice: BrowserLinkedDevice?
    @State private var pendingCloudSyncAction: CloudSyncConfirmation?
    #if os(macOS)
        @State private var inviteAccess: BrowserDeviceLinkAccess = .askAndTabs
    #endif

    private var sanitizedPairingCode: String {
        pairingCode.filter(\.isNumber)
    }

    var body: some View {
        content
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
                await ohm?.activate().deviceLink.refreshTailscaleStatus()
            }
            .onDisappear {
                looksNearby = false
                ohm?.intelligence?.deviceLink.stopBrowsingNearby()
            }
    }

    #if os(macOS)
        private var content: some View {
            VStack(spacing: 0) {
                OrbitSettingsForm {
                    if let cloudSync { cloudSyncRows(cloudSync) }
                    if let deviceLink = ohm?.intelligence?.deviceLink {
                        if deviceLink.canHost { hostingRows(deviceLink) }
                        peerSyncRows(deviceLink)
                    } else {
                        OrbitSettingsProgressRow("Starting Device Link…")
                    }
                }
                if let deviceLink = ohm?.intelligence?.deviceLink {
                    deviceList(deviceLink)
                        .padding([.horizontal, .bottom], OrbitSettingsMetrics.margin)
                }
            }
        }

        @ViewBuilder
        private func cloudSyncRows(_ cloudSync: BrowserCloudSyncController) -> some View {
            OrbitSettingsRow("iCloud") {
                Toggle("Sync with iCloud", isOn: syncsWithICloud(cloudSync))
            }
            OrbitSettingsCaption(
                cloudStatus(of: cloudSync), underCheckbox: true, isError: cloudSync.phase.tone == .danger)
            OrbitSettingsCaption(failure: cloudSync.errorDescription)
            if cloudSync.requiresAppUpdate {
                OrbitSettingsCaption(Text("Update Ohm to sync newer iCloud changes."), isError: true)
            }
            if cloudSync.cloudDataWasRemoved {
                OrbitSettingsCaption(Text("Ohm’s iCloud data was removed from another device."))
            }
            if let conflict = cloudSync.conflict {
                OrbitSettingsCaption(conflictSummary(conflict))
                HStack { conflictButtons(cloudSync) }
            } else if cloudSync.isEnabled {
                HStack { cloudSyncButtons(cloudSync) }
            }
        }

        private func cloudStatus(of cloudSync: BrowserCloudSyncController) -> Text {
            let status = String(localized: cloudSync.phase.title)
            guard let lastSuccessAt = cloudSync.lastSuccessAt else { return Text(verbatim: status) }
            return Text(
                "\(status). Last synced \(lastSuccessAt.formatted(date: .abbreviated, time: .shortened)).")
        }

        @ViewBuilder
        private func hostingRows(_ deviceLink: DeviceLinkSessionStore) -> some View {
            OrbitSettingsRow("This Mac") {
                Toggle(
                    "Allow linked devices",
                    isOn: Binding(
                        get: { deviceLink.isHosting },
                        set: { isOn in Task { await deviceLink.setHosting(isOn) } }
                    )
                )
            }
            .orbitSettingsGroup()
            if deviceLink.isHosting {
                if let tailscale = deviceLink.tailscaleEndpoint {
                    OrbitSettingsCaption(
                        Text(
                            verbatim: "Tailscale "
                                + (deviceLink.listeningPort.map { "\(tailscale):\($0)" } ?? tailscale)),
                        underCheckbox: true)
                }
                if let invite = deviceLink.invite {
                    OrbitSettingsRow("Pairing code") {
                        HStack {
                            Text(verbatim: invite.code).monospacedDigit().textSelection(.enabled)
                            Text(invite.expiresAt, style: .timer).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    OrbitSettingsCaption(Text(verbatim: invite.access.title))
                    HStack {
                        Button("Copy Link") {
                            OrbitSettingsPlatform.copyToPasteboard(invite.url.absoluteString)
                        }
                        Button("Cancel") { Task { await deviceLink.cancelPairing() } }
                    }
                } else {
                    OrbitSettingsPopUp("Invite access", selection: $inviteAccess) {
                        ForEach(BrowserDeviceLinkAccess.allCases) { Text($0.title).tag($0) }
                    }
                    OrbitSettingsCaption(
                        Text("Run Ask & Tabs also lets a device run Ask and approve actions on this Mac."))
                    Button("Show Pairing Invite") {
                        Task { await deviceLink.beginPairing(access: inviteAccess) }
                    }
                }
            }
        }

        @ViewBuilder
        private func peerSyncRows(_ deviceLink: DeviceLinkSessionStore) -> some View {
            OrbitSettingsRow("Direct sync") {
                Toggle("Sync Spaces and tabs with linked devices", isOn: syncsPeers(deviceLink))
            }
            .orbitSettingsGroup()
            OrbitSettingsCaption(
                Text(
                    "Uses your local network or Tailscale, and includes history. Private and locked Spaces never leave this Mac."
                ),
                underCheckbox: true)
            if deviceLink.isPeerSyncEnabled {
                OrbitSettingsCaption(failure: deviceLink.lastPeerSyncError)
                if !deviceLink.syncEligibleMacs.isEmpty {
                    HStack {
                        Button(deviceLink.isSyncingPeers ? "Syncing…" : "Sync Now") {
                            Task { _ = await deviceLink.syncNow() }
                        }
                        .disabled(deviceLink.isSyncingPeers)
                        if let summary = deviceLink.lastPeerSyncSummary {
                            Text("Last synced \(summary.syncedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }

        private func deviceList(_ deviceLink: DeviceLinkSessionStore) -> some View {
            VStack(alignment: .leading, spacing: OrbitSettingsMetrics.listSpacing) {
                List {
                    if !deviceLink.paired.isEmpty {
                        Section("Linked Devices") {
                            ForEach(deviceLink.paired) { linkedRow($0, over: deviceLink) }
                        }
                    }
                    Section("Nearby") {
                        let nearby = unlinkedNearby(deviceLink)
                        if nearby.isEmpty { nearbySearchRow(deviceLink) }
                        ForEach(nearby) { mac in
                            HStack {
                                Label(mac.name, systemImage: mac.symbol)
                                Spacer()
                                Button("Connect…") { beginPairing(with: mac) }
                                    .disabled(deviceLink.lifecycle == .linking)
                            }
                        }
                    }
                }
                .listStyle(.bordered)
                .orbitSettingsBorder()
                .frame(height: 150)
                HStack {
                    if deviceLink.lifecycle == .linking {
                        OrbitSettingsProgressRow("Connecting…")
                    } else if case .failed(let message) = deviceLink.lifecycle {
                        OrbitSettingsCaption(failure: message)
                    }
                    Spacer()
                    Text("Have an invite link?")
                    pasteInviteButton(deviceLink)
                }
            }
        }

        private func linkedRow(_ device: BrowserLinkedDevice, over deviceLink: DeviceLinkSessionStore) -> some View {
            HStack {
                Label(device.name, systemImage: device.symbol)
                Text(
                    device.isReachable
                        ? String(localized: "Online")
                        : String(
                            localized:
                                "Offline · Last seen \(device.lastSeenAt.formatted(.relative(presentation: .named)))"
                        )
                )
                .foregroundStyle(.secondary)
                Spacer()
                if deviceLink.isPeerSyncEnabled {
                    Toggle("Sync", isOn: syncs(device, over: deviceLink))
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
                if let cloudSync {
                    cloudSyncSection(cloudSync)
                }

                if let deviceLink = ohm?.intelligence?.deviceLink {
                    Section {
                        Toggle(
                            "Sync Spaces & Tabs Over Device Link",
                            isOn: syncsPeers(deviceLink)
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

                    let unlinkedNearby = unlinkedNearby(deviceLink)
                    Section {
                        if unlinkedNearby.isEmpty {
                            nearbySearchRow(deviceLink)
                        } else {
                            ForEach(unlinkedNearby) { mac in
                                HStack {
                                    Label(mac.name, systemImage: mac.symbol)
                                    Spacer()
                                    Button("Connect") {
                                        beginPairing(with: mac)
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
                            pasteInviteButton(deviceLink)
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
                        Text(
                            "On your Mac, open Ohm Settings → Devices, turn on Allow Linked Devices, and click Show Pairing Invite."
                        )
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
                                            isOn: syncs(device, over: deviceLink)
                                        )
                                        .labelsHidden()
                                    }
                                    Button("Remove", role: .destructive) {
                                        pendingRemoveDevice = device
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("Remove", systemImage: "trash") {
                                        pendingRemoveDevice = device
                                    }
                                    .tint(.red)
                                }
                            }
                        }
                    } header: {
                        Text("Linked Devices")
                    }
                } else {
                    Section("Devices") {
                        OrbitSettingsProgressRow("Starting Device Link…")
                    }
                }
            }
            .formStyle(.grouped)
        }
    #endif

    // MARK: - Actions - Bindings

    private func syncsWithICloud(_ cloudSync: BrowserCloudSyncController) -> Binding<Bool> {
        Binding(get: { cloudSync.isEnabled }, set: { cloudSync.isEnabled = $0 })
    }

    private func syncsPeers(_ deviceLink: DeviceLinkSessionStore) -> Binding<Bool> {
        Binding(
            get: { deviceLink.isPeerSyncEnabled },
            set: { isOn in Task { await deviceLink.setPeerSyncEnabled(isOn) } })
    }

    private func syncs(_ device: BrowserLinkedDevice, over deviceLink: DeviceLinkSessionStore) -> Binding<Bool> {
        Binding(
            get: { device.syncGranted },
            set: { granted in Task { await deviceLink.setSyncGranted(granted, for: device.id) } })
    }

    // MARK: - Actions - Pairing

    private func unlinkedNearby(_ deviceLink: DeviceLinkSessionStore) -> [BrowserNearbyDevice] {
        let paired = Set(deviceLink.paired.map { $0.id.uuidString.lowercased() })
        return deviceLink.nearby.filter { !paired.contains($0.id.lowercased()) }
    }

    /// Starts looking for Macs nearby when the person asks, and then says so.
    @ViewBuilder
    private func nearbySearchRow(_ deviceLink: DeviceLinkSessionStore) -> some View {
        if looksNearby {
            OrbitSettingsProgressRow("Looking for nearby Macs running Ohm…")
        } else {
            Button("Look for Nearby Macs") {
                looksNearby = true
                deviceLink.startBrowsingNearby()
            }
        }
    }

    private func beginPairing(with mac: BrowserNearbyDevice) {
        pairingCode = ""
        pairingNearbyMac = mac
    }

    private func pasteInviteButton(_ deviceLink: DeviceLinkSessionStore) -> some View {
        PasteButton(payloadType: String.self) { items in
            guard let raw = items.first?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
            Task { _ = await deviceLink.link(using: raw) }
        }
        .disabled(deviceLink.lifecycle == .linking)
    }

    // MARK: - Actions - Sections

    #if os(iOS)
        @ViewBuilder
        private func cloudSyncSection(_ cloudSync: BrowserCloudSyncController) -> some View {
            Section("iCloud Sync") {
                Toggle("Sync with iCloud", isOn: syncsWithICloud(cloudSync))

                LabeledContent("Status") {
                    Label(String(localized: cloudSync.phase.title), systemImage: cloudSync.phase.symbol)
                        .foregroundStyle(statusColor(for: cloudSync.phase.tone))
                        // A label that may wrap has the row take the height of its narrowest measure.
                        .lineLimit(1)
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
                    conflictSummary(conflict)
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    conflictButtons(cloudSync)
                } else if cloudSync.isEnabled {
                    HStack { cloudSyncButtons(cloudSync) }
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
    #endif

    private func conflictSummary(_ conflict: BrowserCloudSyncConflictSummary) -> Text {
        Text(
            "This device has ^[\(conflict.localSpaceCount) Space](inflect: true) (^[\(conflict.localRecordCount) item](inflect: true)) and iCloud has ^[\(conflict.cloudSpaceCount) Space](inflect: true) (^[\(conflict.cloudRecordCount) item](inflect: true))."
        )
    }

    @ViewBuilder
    private func conflictButtons(_ cloudSync: BrowserCloudSyncController) -> some View {
        Button("Keep This Device") {
            pendingCloudSyncAction = .replaceCloud(token: cloudSync.reconciliationToken)
        }

        Button("Replace This Device with iCloud", role: .destructive) {
            pendingCloudSyncAction = .replaceDevice(token: cloudSync.reconciliationToken)
        }
    }

    @ViewBuilder
    private func cloudSyncButtons(_ cloudSync: BrowserCloudSyncController) -> some View {
        let isBusy = cloudSync.phase == .syncing || cloudSync.phase == .checking
        Button("Sync Now") { Task { await cloudSync.syncNow() } }
            .buttonStyle(.bordered)
            .disabled(isBusy)
        Button("Pull from iCloud…") { pendingCloudSyncAction = .pullFromICloud }
            #if os(iOS)
                .buttonStyle(.borderless)
            #endif
            .disabled(isBusy || cloudSync.phase.keepsCloudOutOfReach)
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

        #if os(macOS)
            OrbitSettingsForm {
                Text("Enter the 6-digit pairing code shown on \(mac.name).")
                OrbitSettingsRow("Pairing code") {
                    TextField("6-digit code", text: $pairingCode)
                        .labelsHidden()
                        .frame(width: 120)
                        .monospacedDigit()
                        .disabled(isLinking)
                        .onSubmit(submit)
                }
                if isLinking {
                    OrbitSettingsProgressRow("Connecting to \(mac.name)…")
                } else if case .failed(let message) = deviceLink?.lifecycle {
                    OrbitSettingsCaption(failure: message)
                }
                HStack {
                    Button("Cancel", role: .cancel) { pairingNearbyMac = nil }
                        .disabled(isLinking)
                    Button("Connect", action: submit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isLinking || sanitizedPairingCode.count < 6)
                }
                .orbitSettingsGroup()
            }
        #else
            NavigationStack {
                Form {
                    Section {
                        LabeledContent("Mac", value: mac.name)
                        TextField("6-digit code", text: $pairingCode)
                            .font(.title3.monospacedDigit())
                            .keyboardType(.numberPad)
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
                .navigationBarTitleDisplayMode(.inline)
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

    private var isUnlocking: Bool { isUnlockingSpace || spaceAccess.isAuthenticating(space) }

    #if os(macOS)
        var body: some View {
            Text(description)
            unlockButton
        }
    #else
        var body: some View {
            Section("Locked Space") {
                ContentUnavailableView {
                    Label("Space Locked", systemImage: "lock.fill")
                } description: {
                    Text(description)
                } actions: {
                    unlockButton.buttonStyle(.borderedProminent)
                }
            }
        }
    #endif

    private var unlockButton: some View {
        Button(isUnlocking ? "Unlocking…" : "Unlock") {
            guard !isUnlocking else { return }
            isUnlockingSpace = true
            Task {
                defer { isUnlockingSpace = false }
                _ = await spaceAccess.unlock(space)
            }
        }
        .disabled(isUnlocking)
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
    #if os(macOS)
        @State private var showsWebsiteData = false
        @State private var showsWebsitePermissions = false
        @State private var websiteQuery = ""
        @State private var selectedSites: Set<String> = []
    #endif

    private var selectedSpace: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    var body: some View {
        content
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
                        OrbitSettingsPopUp("Clear browsing data", selection: $range) { rangeOptions }
                            .orbitSettingsGroup()
                        categoryToggles
                        HStack {
                            Button("Clear Data…") { askToClear(space) }
                                .disabled(categories.isEmpty || isClearing)
                            if let clearOutcome { Text(verbatim: clearOutcome).foregroundStyle(.secondary) }
                        }

                        OrbitSettingsRow("Website data") {
                            Button("Manage Website Data…") { showsWebsiteData = true }
                        }
                        .orbitSettingsGroup()
                        OrbitSettingsRow("Website permissions") {
                            Button("Manage Website Permissions…") { showsWebsitePermissions = true }
                        }
                    }
                }
            }
            .sheet(isPresented: $showsWebsiteData) { confirmingWebsiteDataRemoval(websiteDataSheet) }
            .sheet(isPresented: $showsWebsitePermissions) {
                if let space = selectedSpace { OrbitWebsitePermissionsSheet(core: browser.core, space: space) }
            }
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
            confirmingWebsiteDataRemoval(form)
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

    /// Asks before removing every site's data, over whatever lists the sites.
    private func confirmingWebsiteDataRemoval(_ sites: some View) -> some View {
        sites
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
