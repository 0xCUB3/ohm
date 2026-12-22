import OhmCore
import SwiftUI

/// The Passwords pane: a Space's saved logins and passkeys, bringing them in from another app and
/// sending them to one, and what agents may use.
struct OrbitVaultSettingsPane: View {
    // MARK: - Types

    /// What the list was loaded for. It loads again when any of it changes.
    private struct LoadKey: Hashable {
        let spaceID: UUID?
        let isLocked: Bool
        let savedRevision: Int
        let changes: Int
    }

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController

    @Environment(OhmAgentVaultController.self) private var vault: OhmAgentVaultController?
    @State private var selectedSpaceID: UUID?
    @State private var items: [VaultListItem] = []
    @State private var loadedSpaceID: UUID?
    @State private var auditEntries: [VaultAuditEntry] = []
    @State private var showsActivity = false
    /// How many times this pane changed what is saved.
    @State private var changes = 0
    /// Changes when a policy does, which `UserDefaults` keeps where no view sees it.
    @State private var policyRevision = 0

    private var selectedSpace: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    private var loadKey: LoadKey {
        LoadKey(
            spaceID: selectedSpace?.id, isLocked: selectedSpace.map { spaceAccess.isLocked($0) } ?? false,
            savedRevision: vault?.imports.savedRevision ?? 0, changes: changes)
    }

    private func visibleItems(of space: SpaceModel) -> [VaultListItem]? {
        loadedSpaceID == space.id ? items : nil
    }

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
            .task(id: loadKey) { await load() }
            .onDisappear { vault?.secrets.forgetApprovals() }
    }

    // MARK: - Actions - Layout

    #if os(macOS)
        private var content: some View {
            VStack(spacing: 0) {
                if browser.spaceModels.count > 1 {
                    OrbitSettingsForm {
                        OrbitSettingsSpacePopUp(spaces: browser.spaceModels, selection: $selectedSpaceID)
                    }
                    .padding(.bottom, -OrbitSettingsMetrics.margin)
                }
                if let space = selectedSpace, let vault {
                    if spaceAccess.isLocked(space) {
                        OrbitSettingsForm { lockedSection(space) }
                    } else {
                        OrbitVaultItemBrowser(
                            items: visibleItems(of: space),
                            actions: actions(in: space, vault: vault),
                            policy: { itemPolicy(of: $0, in: space, vault: vault) },
                            defaultPolicy: spacePolicy(of: space, in: vault).wrappedValue,
                            exportSelection: { ids in
                                OrbitVaultExportButton(
                                    title: "Export Selected…", space: space, ids: ids, browser: browser, vault: vault
                                )
                                .disabled(vault.imports.spaceID != nil)
                            }
                        )
                        .id(space.id)
                        OrbitSettingsForm {
                            OrbitSettingsRow("Import and export") {
                                OrbitVaultTransferControls(space: space, browser: browser, vault: vault)
                            }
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
                                Text(verbatim: spacePolicy(of: space, in: vault).wrappedValue.summary))
                        }
                        .padding(.top, -OrbitSettingsMetrics.margin)
                        .sheet(isPresented: $showsActivity) {
                            OrbitSettingsSheet {
                                List { activityRows }
                                    .orbitSettingsList(empty: auditEntries.isEmpty ? "No Agent Activity" : nil)
                            }
                            .task { await loadActivity(of: space, from: vault) }
                        }
                    }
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
                            Text(verbatim: spacePolicy(of: space, in: vault).wrappedValue.summary)
                        }
                        OrbitVaultItemSection(
                            items: visibleItems(of: space),
                            actions: actions(in: space, vault: vault),
                            policy: { itemPolicy(of: $0, in: space, vault: vault) },
                            defaultPolicy: spacePolicy(of: space, in: vault).wrappedValue
                        )
                        .id(space.id)
                    }
                }
            }
            .formStyle(.grouped)
        }
    #endif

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

    private var policyChoices: some View {
        ForEach(VaultAgentPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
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

    // MARK: - Actions - Passwords

    private func actions(in space: SpaceModel, vault: OhmAgentVaultController) -> OrbitVaultItemActions {
        OrbitVaultItemActions(
            reveal: { try await vault.secrets.reveal($0, in: space.id, browser: browser) },
            save: { secret, isNew in
                try await vault.secrets.save(secret, isNew: isNew, in: space.id, browser: browser)
                changes += 1
            },
            delete: { items in
                // One that fails partway still deleted the ones before it.
                defer { changes += 1 }
                try await vault.secrets.delete(items, in: space.id, browser: browser)
            },
            makePassword: {
                try? browser.core.query(StrongPassword(requirements: .none, style: .grouped)).drawPassword()
            })
    }

    // MARK: - Actions - Policies

    private func spacePolicy(of space: SpaceModel, in vault: OhmAgentVaultController) -> Binding<VaultAgentPolicy> {
        _ = policyRevision
        return Binding(
            get: { vault.spaceDefaultPolicy(for: space.id) },
            set: { policy in
                guard !spaceAccess.isLocked(space) else { return }
                vault.setSpaceDefaultPolicy(policy, for: space.id)
                policyRevision += 1
            })
    }

    private func itemPolicy(
        of id: UUID, in space: SpaceModel, vault: OhmAgentVaultController
    ) -> Binding<VaultAgentPolicy?> {
        _ = policyRevision
        return Binding(
            get: { vault.credentialPolicyOverride(for: id, in: space.id) },
            set: { policy in
                guard !spaceAccess.isLocked(space) else { return }
                vault.setCredentialPolicy(policy, for: id, in: space.id)
                policyRevision += 1
            })
    }

    // MARK: - Actions - Loading

    private func load() async {
        guard let space = selectedSpace, let vault, !spaceAccess.isLocked(space) else {
            items = []
            auditEntries = []
            showsActivity = false
            loadedSpaceID = nil
            return
        }
        let loaded = (try? await vault.listItems(in: space.id, browser: browser)) ?? []
        guard !Task.isCancelled, !spaceAccess.isLocked(space) else { return }
        items = loaded
        loadedSpaceID = space.id
    }

    private func loadActivity(of space: SpaceModel, from vault: OhmAgentVaultController) async {
        let entries = await vault.auditLog.recent(limit: 500)
        guard !spaceAccess.isLocked(space) else { return }
        auditEntries = Array(entries.filter { $0.spaceID == space.id }.prefix(50))
    }
}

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
