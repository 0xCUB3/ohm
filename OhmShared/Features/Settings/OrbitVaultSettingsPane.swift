import OhmCore
import SwiftUI

/// The Passwords pane: opens Passwords, brings some in from another app and sends them to one,
/// and says what agents may use.
struct OrbitVaultSettingsPane: View {
    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    #if !os(macOS)
        @State private var passwords: OrbitPasswordsModel?
    #endif
    @Environment(OhmAgentVaultController.self) private var vault: OhmAgentVaultController?
    @State private var auditEntries: [VaultAuditEntry] = []
    @State private var showsActivity = false
    @State private var showsExcluded = false
    @State private var counts: SavedSecretCounts?

    var body: some View {
        content
            .onAppear { vault?.exports.dismiss() }
            .task(id: SavedSignInWatch.active?.revision) { counts = await vault?.counts() }
    }

    // MARK: - Actions - Layout

    #if os(macOS)
        private var content: some View {
            OrbitSettingsForm {
                if let vault {
                    OrbitSettingsRow("Passwords") {
                        Button("Open Passwords…") { OrbitSettingsPlatform.openPasswords() }
                    }
                    .orbitSettingsGroup()
                    if let counts { OrbitSettingsCaption(Text(verbatim: counts.summary)) }
                    if let isOn = SystemAutofill.shared.isOn {
                        OrbitSettingsRow("Fill in other apps") {
                            Button(isOn ? "AutoFill Settings…" : "Turn On…", action: openAutofill)
                        }
                        .orbitSettingsGroup()
                    }
                    if !browser.excludedPasswordSites.isEmpty {
                        Button("Show Excluded Websites…") { showsExcluded = true }.buttonStyle(.link)
                    }
                    OrbitSettingsRow("Import and export") { OrbitVaultTransferControls(browser: browser, vault: vault) }
                        .orbitSettingsGroup()
                    OrbitSettingsRow("Agents can use passwords") {
                        HStack {
                            Picker("Agents can use passwords", selection: Bindable(vault).defaultPolicy) {
                                policyChoices
                            }
                            .labelsHidden().orbitSettingsPopUpWidth(180)
                            Button("Agent Activity…") { showsActivity = true }
                        }
                    }
                    .orbitSettingsGroup()
                    OrbitSettingsCaption(policySummary(of: vault))
                }
            }
            .sheet(isPresented: $showsExcluded) { OrbitExcludedWebsitesSheet(browser: browser) }
            .sheet(isPresented: $showsActivity) {
                if let vault {
                    OrbitSettingsSheet {
                        List { activityRows }.orbitSettingsList(empty: auditEntries.isEmpty ? "No Agent Activity" : nil)
                    }
                    .task { await loadActivity(from: vault) }
                }
            }
        }
    #else
        private var content: some View {
            Form {
                if let vault {
                    Section {
                        Button("Open Passwords", systemImage: "key") {
                            passwords = OrbitPasswordsModel(browser: browser, spaceAccess: spaceAccess, vault: vault)
                        }
                    } footer: {
                        if let counts { Text(verbatim: counts.summary) }
                    }
                    if let isOn = SystemAutofill.shared.isOn {
                        Section {
                            Button(
                                isOn ? "AutoFill Settings" : "Turn On AutoFill", systemImage: "keyboard",
                                action: openAutofill)
                        } footer: {
                            Text(
                                isOn
                                    ? "Ohm fills your passwords and passkeys above the keyboard, in Ohm and in other apps."
                                    : "Ohm can fill your passwords and passkeys above the keyboard, in Ohm and in other apps."
                            )
                        }
                    }
                    let excluded = browser.excludedPasswordSites
                    if !excluded.isEmpty {
                        Section {
                            ForEach(excluded, id: \.self) { Text(verbatim: $0.shortName) }.onDelete {
                                for index in $0 { browser.allowSavingCredentials(for: excluded[index]) }
                            }
                        } header: {
                            Text("Excluded Websites")
                        } footer: {
                            Text("Ohm doesn’t offer to save passwords for these websites.")
                        }
                    }
                    Section("Import and export") { OrbitVaultTransferControls(browser: browser, vault: vault) }
                    Section {
                        Picker("Agents can use passwords", selection: Bindable(vault).defaultPolicy) { policyChoices }
                        DisclosureGroup("Agent activity", isExpanded: $showsActivity) {
                            if auditEntries.isEmpty { Text("No Agent Activity").foregroundStyle(.secondary) }
                            activityRows
                        }
                        .task(id: showsActivity) { if showsActivity { await loadActivity(from: vault) } }
                    } footer: {
                        policySummary(of: vault)
                    }
                }
            }
            .formStyle(.grouped)
            .fullScreenCover(isPresented: Binding(get: { passwords != nil }, set: { if !$0 { passwords = nil } })) {
                if let passwords { OrbitPasswordsView(model: passwords, onDone: { self.passwords = nil }) }
            }
        }
    #endif

    @ViewBuilder private var policyChoices: some View {
        Text("Default").tag(VaultAgentPolicy?.none)
        Divider()
        ForEach(VaultAgentPolicy.allCases, id: \.self) { Text(policyLabel(for: $0)).tag(Optional($0)) }
    }

    private func policyLabel(for policy: VaultAgentPolicy) -> LocalizedStringResource {
        switch policy {
        case .never: "Never"
        case .ask: "Ask First"
        case .whileUnlocked: "When Unlocked"
        case .always: "Always Allow"
        }
    }

    /// What the choice means, or what happens while there is none.
    private func policySummary(of vault: OhmAgentVaultController) -> Text {
        if let choice = vault.defaultPolicy { return Text(verbatim: choice.summary) }
        return Text("Only Agents can sign in, and ask first unless \(TrustDialMode.handsFree.title) is on.")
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
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Actions - Loading

    private func openAutofill() { Task { await SystemAutofill.shared.turnOnOrShowSettings() } }

    /// The latest activity, but for what happened in a Space that is locked now.
    private func loadActivity(from vault: OhmAgentVaultController) async {
        let locked = spaceAccess.lockedSpaceIDs
        var visible: [VaultAuditEntry] = []
        visible.reserveCapacity(50)
        for entry in await vault.auditLog.recent(limit: 500) {
            if let spaceID = entry.spaceID, locked.contains(spaceID) { continue }
            visible.append(entry)
            if visible.count == 50 { break }
        }
        auditEntries = visible
    }
}

#if os(macOS)
    /// The websites the person asked never to save passwords for, where they can take that back.
    private struct OrbitExcludedWebsitesSheet: View {
        // MARK: - Variables

        let browser: BrowserStore
        @State private var selection: Set<CredentialOrigin> = []

        var body: some View {
            let sites = browser.excludedPasswordSites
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
                    .orbitSettingsListButton().disabled(selection.isEmpty)
            }
        }

        // MARK: - Actions - Changing

        private func remove() {
            for site in selection { browser.allowSavingCredentials(for: site) }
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
        case .useAccount: String(localized: "Used account")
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
