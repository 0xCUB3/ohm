import OhmCore
import SwiftUI

/// The Passwords pane: opens a Space's Passwords, brings some in from another app and sends them to one,
/// and says what agents may use.
struct OrbitVaultSettingsPane: View {
    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    #if !os(macOS)
        @State private var passwords: OrbitPasswordsModel?
    #endif

    @Environment(OhmAgentVaultController.self) private var vault: OhmAgentVaultController?
    @State private var selectedSpaceID: UUID?
    @State private var auditEntries: [VaultAuditEntry] = []
    @State private var showsActivity = false
    @State private var showsExcluded = false
    /// Changes when a policy does, which `UserDefaults` keeps where no view sees it.
    @State private var policyRevision = 0

    private var selectedSpace: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    private var isLocked: Bool { selectedSpace.map { spaceAccess.isLocked($0) } ?? true }

    var body: some View {
        content
            .onAppear {
                guard selectedSpaceID == nil else { return }
                selectedSpaceID = vault?.imports.spaceID ?? browser.selectedSpaceID
            }
            .onChange(of: selectedSpaceID) { _, spaceID in
                if let spaceID { vault?.imports.retarget(to: spaceID) }
                vault?.exports.dismiss()
            }
            .onChange(of: isLocked) { _, isLocked in
                guard isLocked else { return }
                auditEntries = []
                showsActivity = false
            }
    }

    // MARK: - Actions - Layout

    #if os(macOS)
        private var content: some View {
            OrbitSettingsForm {
                OrbitSettingsSpacePopUp(spaces: browser.spaceModels, selection: $selectedSpaceID)
                if let space = selectedSpace, let vault {
                    if spaceAccess.isLocked(space) {
                        lockedSection(space)
                    } else {
                        OrbitSettingsRow("Passwords") {
                            Button("Open Passwords…") { OrbitSettingsPlatform.openPasswords(space.id) }
                        }
                        if !excludedSites(of: space).isEmpty {
                            Button("Show Excluded Websites…") { showsExcluded = true }.buttonStyle(.link)
                        }
                        OrbitSettingsRow("Import and export") {
                            OrbitVaultTransferControls(space: space, browser: browser, vault: vault)
                        }
                        .orbitSettingsGroup()
                        OrbitSettingsRow("Agents can use passwords") {
                            HStack {
                                Picker("Agents can use passwords", selection: spacePolicy(of: space, in: vault)) {
                                    policyChoices
                                }
                                .labelsHidden()
                                .orbitSettingsPopUpWidth(180)
                                Button("Agent Activity…") { showsActivity = true }
                            }
                        }
                        .orbitSettingsGroup()
                        OrbitSettingsCaption(
                            policySummary(of: space, in: vault))
                    }
                }
            }
            .sheet(isPresented: $showsExcluded) {
                if let space = selectedSpace { OrbitExcludedWebsitesSheet(space: space, browser: browser) }
            }
            .sheet(isPresented: $showsActivity) {
                if let space = selectedSpace, let vault {
                    OrbitSettingsSheet {
                        List { activityRows }
                            .orbitSettingsList(empty: auditEntries.isEmpty ? "No Agent Activity" : nil)
                    }
                    .task { await loadActivity(of: space, from: vault) }
                }
            }
        }
    #else
        private var content: some View {
            Form {
                if browser.spaceModels.count > 1 {
                    Section { Picker("Space", selection: $selectedSpaceID) { spaceChoices } }
                }
                if let space = selectedSpace, let vault {
                    if spaceAccess.isLocked(space) {
                        lockedSection(space)
                    } else {
                        Section {
                            Button("Open Passwords", systemImage: "key") {
                                passwords = OrbitPasswordsModel(
                                    browser: browser, spaceAccess: spaceAccess, vault: vault, spaceID: space.id)
                            }
                        }
                        let excluded = excludedSites(of: space)
                        if !excluded.isEmpty {
                            Section {
                                ForEach(excluded, id: \.self) { Text(verbatim: $0.shortName) }
                                    .onDelete { places in
                                        for site in places.map({ excluded[$0] }) {
                                            browser.allowSavingCredentials(for: site, in: space.id)
                                        }
                                    }
                            } header: {
                                Text("Excluded Websites")
                            } footer: {
                                Text("Ohm doesn’t offer to save passwords for these websites.")
                            }
                        }
                        Section("Import and export") {
                            OrbitVaultTransferControls(space: space, browser: browser, vault: vault)
                        }
                        Section {
                            Picker("Agents can use passwords", selection: spacePolicy(of: space, in: vault)) {
                                policyChoices
                            }
                            DisclosureGroup("Agent activity", isExpanded: $showsActivity) {
                                if auditEntries.isEmpty { Text("No Agent Activity").foregroundStyle(.secondary) }
                                activityRows
                            }
                            .task(id: showsActivity) {
                                if showsActivity { await loadActivity(of: space, from: vault) }
                            }
                        } footer: {
                            policySummary(of: space, in: vault)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .fullScreenCover(isPresented: Binding(get: { passwords != nil }, set: { if !$0 { passwords = nil } })) {
                if let passwords { OrbitPasswordsView(model: passwords, onDone: { self.passwords = nil }) }
            }
        }
    #endif

    private func excludedSites(of space: SpaceModel) -> [CredentialOrigin] {
        space.settings.credentialPreferences.neverSavedSites
    }

    private func lockedSection(_ space: SpaceModel) -> some View {
        OrbitSettingsLockedSpaceSection(
            space: space, spaceAccess: spaceAccess,
            description: "Unlock \(space.settings.name) to see its passwords."
        )
        .id(space.id)
    }

    private var spaceChoices: some View {
        ForEach(browser.spaceModels) { Text($0.settings.name).tag(Optional($0.id)) }
    }

    @ViewBuilder
    private var policyChoices: some View {
        Text("Default").tag(VaultAgentPolicy?.none)
        Divider()
        ForEach(VaultAgentPolicy.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
    }

    /// What the Space's choice means, or what happens while there is none.
    private func policySummary(of space: SpaceModel, in vault: OhmAgentVaultController) -> Text {
        if let choice = spacePolicy(of: space, in: vault).wrappedValue { return Text(verbatim: choice.summary) }
        return Text(
            "Only Ask in \(TrustDialMode.handsFree.title) can use saved passwords, codes and passkeys. You confirm that once."
        )
    }

    private var activityRows: some View {
        ForEach(auditEntries) { entry in
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.action.title), \(entry.outcome.title.localizedLowercase)")
                HStack {
                    Text(verbatim: entry.rpId ?? entry.origin).lineLimit(1)
                    Spacer()
                    Text(entry.timestamp, format: .dateTime.month().day().hour().minute())
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Actions - Policies

    private func spacePolicy(of space: SpaceModel, in vault: OhmAgentVaultController) -> Binding<VaultAgentPolicy?> {
        _ = policyRevision
        return Binding(
            get: { vault.spacePolicyChoice(for: space.id) },
            set: { policy in
                guard !spaceAccess.isLocked(space) else { return }
                vault.setSpaceDefaultPolicy(policy, for: space.id)
                policyRevision += 1
            })
    }

    // MARK: - Actions - Loading

    private func loadActivity(of space: SpaceModel, from vault: OhmAgentVaultController) async {
        let entries = await vault.auditLog.recent(limit: 500)
        guard !spaceAccess.isLocked(space) else { return }
        auditEntries = Array(entries.filter { $0.spaceID == space.id }.prefix(50))
    }
}

#if os(macOS)
    /// The websites the person asked never to save passwords for, where they can take that back.
    private struct OrbitExcludedWebsitesSheet: View {
        // MARK: - Variables

        let space: SpaceModel
        let browser: BrowserStore

        @State private var selection: Set<CredentialOrigin> = []

        var body: some View {
            let sites = space.settings.credentialPreferences.neverSavedSites
            OrbitSettingsSheet {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Excluded Websites").font(.headline)
                    Text("Ohm doesn’t offer to save passwords for these websites.").foregroundStyle(.secondary)
                }
                List(sites, id: \.self, selection: $selection) { Text(verbatim: $0.shortName) }
                    .orbitSettingsList(empty: sites.isEmpty ? "No Excluded Websites" : nil)
                    .onDeleteCommand(perform: remove)
            } actions: {
                Button("Remove", systemImage: "minus", action: remove)
                    .orbitSettingsListButton()
                    .disabled(selection.isEmpty)
            }
        }

        // MARK: - Actions - Changing

        private func remove() {
            for site in selection { browser.allowSavingCredentials(for: site, in: space.id) }
            selection = []
        }
    }
#endif

extension VaultAuditEntry.Action {
    fileprivate var title: String {
        switch self {
        case .list: String(localized: "Listed passwords")
        case .fillPassword: String(localized: "Filled password")
        case .fillTOTP: String(localized: "Filled verification code")
        case .signPasskey: String(localized: "Used passkey")
        case .createPasskey: String(localized: "Created passkey")
        case .importCXF: String(localized: "Imported passwords")
        case .exportCXF: String(localized: "Exported passwords")
        case .savePassword: String(localized: "Saved new password")
        }
    }
}

extension VaultAuditEntry.Outcome {
    fileprivate var title: String {
        switch self {
        case .allowed: String(localized: "Allowed")
        case .denied: String(localized: "Denied")
        case .failed: String(localized: "Failed")
        }
    }
}
