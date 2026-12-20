import OhmCore
import SwiftUI

// MARK: - Devices (Device Link)

struct OrbitDevicesSettingsPane: View {
    let ohm: OhmIntelligenceHost?

    @State private var pairingNearbyMac: BrowserNearbyDevice?
    @State private var pairingCode = ""
    @State private var pendingRemoveDevice: BrowserLinkedDevice?

    private var sanitizedPairingCode: String {
        pairingCode.filter(\.isNumber)
    }

    var body: some View {
        Form {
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
                            if let invite = deviceLink.invite {
                                LabeledContent("Pairing Code", value: invite.code)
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
                                Button("Show Pairing Invite") {
                                    Task { await deviceLink.beginPairing() }
                                }
                            }
                        }
                    }
                }

                let pairedIDStrings = Set(deviceLink.paired.map { $0.id.uuidString.lowercased() })
                let pairedNames = Set(deviceLink.paired.map { $0.name.lowercased() })
                let unlinkedNearby = deviceLink.nearby.filter {
                    !pairedIDStrings.contains($0.id.lowercased()) && !pairedNames.contains($0.name.lowercased())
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
                    Text(
                        "On your Mac, open Ohm Settings → Devices, turn on Allow Linked Devices, and click Show Pairing Invite."
                    )
                }

                Section("Linked Devices") {
                    if deviceLink.paired.isEmpty {
                        Text("No linked devices")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(deviceLink.paired) { device in
                            HStack {
                                Label(device.name, systemImage: device.symbol)
                                Spacer()
                                Text(device.isReachable ? "Online" : "Offline")
                                    .font(.caption)
                                    .foregroundStyle(device.isReachable ? .green : .secondary)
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
        .task {
            let deviceLink = ohm?.activate().deviceLink
            deviceLink?.startBrowsingNearby()
        }
        .onDisappear {
            ohm?.intelligence?.deviceLink.stopBrowsingNearby()
        }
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

// MARK: - Privacy & Website Data

struct OrbitPrivacySettingsPane: View {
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
                clearDataSection(for: space)
                websiteDataSection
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
        .task(id: selectedSpace?.profileID) {
            guard let space = selectedSpace, !spaceAccess.isLocked(space) else {
                websiteData = nil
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
        if clear.categories.contains(where: \.clearsHistory) {
            do {
                try browser.family.commit(
                    ClearHistory(workspaceID: clear.workspaceID, spaceID: clear.spaceID, range: clear.range),
                    from: browser
                )
            } catch {
                clearOutcome = String(localized: "Couldn’t clear everything")
                return
            }
        }
        let erased = await browser.core.deleteData(
            DeleteBrowsingData(
                requestID: clear.requestID,
                profileID: space.profileID,
                ephemeral: browser.isPrivateBrowsing,
                range: clear.range,
                categories: clear.categories
            )
        )
        clearOutcome = erased ? String(localized: "Cleared") : String(localized: "Couldn’t clear everything")
        await websiteData?.read()
    }
}
