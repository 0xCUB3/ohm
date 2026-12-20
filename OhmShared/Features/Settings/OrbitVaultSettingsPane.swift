import OhmCore
import SwiftUI

/// Settings pane for Ohm Vault: saved logins (passwords + TOTP), Ohm Vault passkeys,
/// per-Space and per-credential Agent Access Policy, Apple Passwords / FIDO CXF import,
/// and the local secret-free agent audit log.
struct OrbitVaultSettingsPane: View {
    // MARK: - Types

    private struct SpaceReloadKey: Hashable {
        let id: UUID?
        let isLocked: Bool
    }

    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController

    @Environment(OhmAgentVaultController.self) private var vault: OhmAgentVaultController?
    @State private var selectedSpaceID: UUID?
    @State private var loadedSpaceID: UUID?
    @State private var reloadGeneration = 0
    @State private var summaries: [VaultCredentialSummary] = []
    @State private var auditEntries: [VaultAuditEntry] = []
    @State private var isLoading = false
    @State private var isUnlockingSpace = false
    @State private var statusMessage: String?

    private var selectedSpace: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    private var reloadKey: SpaceReloadKey {
        let space = selectedSpace
        return SpaceReloadKey(id: space?.id, isLocked: space.map { spaceAccess.isLocked($0) } ?? false)
    }

    var body: some View {
        Form {
            OrbitSettingsSpacePickerSection(spaces: browser.spaceModels, selection: $selectedSpaceID)

            if let space = selectedSpace, let vault {
                if spaceAccess.isLocked(space) {
                    Section("Locked Space") {
                        let isUnlocking = isUnlockingSpace || spaceAccess.isAuthenticating(space)
                        ContentUnavailableView {
                            Label("Space Locked", systemImage: "lock.fill")
                        } description: {
                            Text("Unlock \(space.settings.name) to view or manage Ohm Vault credentials.")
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
                } else {
                    importSection(space: space, vault: vault)
                    policySection(space: space, vault: vault)
                    credentialsSection(space: space, vault: vault)
                    auditSection(space: space)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if selectedSpaceID == nil { selectedSpaceID = browser.selectedSpaceID }
        }
        .task(id: reloadKey) {
            await reload(for: selectedSpace)
        }
        .onChange(of: vault?.lastImportSummary) { _, _ in
            Task { await reload(for: selectedSpace) }
        }
    }

    // MARK: - Actions - Sections

    @ViewBuilder
    private func importSection(space: SpaceModel, vault: OhmAgentVaultController) -> some View {
        Section("Import from Apple Passwords") {
            if let plan = vault.pendingCXFPlan {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Ready to import from \(plan.summary.exporterDisplayName)")
                        .font(.headline)
                    LabeledContent("New logins", value: "\(plan.summary.newLogins)")
                    if plan.summary.updatedLogins > 0 {
                        LabeledContent("Updated logins", value: "\(plan.summary.updatedLogins)")
                    }
                    if plan.summary.totpCount > 0 {
                        LabeledContent("Verification codes (TOTP)", value: "\(plan.summary.totpCount)")
                    }
                    if plan.summary.newPasskeys > 0 {
                        LabeledContent("New passkeys", value: "\(plan.summary.newPasskeys)")
                    }
                    if plan.summary.duplicateLogins + plan.summary.duplicatePasskeys > 0 {
                        LabeledContent(
                            "Duplicates skipped",
                            value: "\(plan.summary.duplicateLogins + plan.summary.duplicatePasskeys)"
                        )
                    }
                    HStack {
                        Button("Cancel", role: .cancel) {
                            vault.cancelPendingImport()
                        }
                        Spacer()
                        Button("Import to \(space.settings.name)") {
                            Task { await commitImport(space: space, vault: vault) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(plan.summary.totalNewOrUpdated == 0)
                    }
                }
                .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Transfer passwords, passkeys, and verification codes securely without CSV files.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    #if os(macOS)
                        Text("In Apple Passwords, choose File › Export Data to Another App… and pick Ohm.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    #else
                        Text("In Apple Passwords, choose Export Data to Another App and pick Ohm.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    #endif
                    #if os(macOS)
                        HStack {
                            Button("Open Apple Passwords…") {
                                OrbitSettingsPlatform.openApplePasswordsApp()
                            }
                            Spacer()
                            if vault.isImportingCXF {
                                ProgressView().controlSize(.small)
                            }
                        }
                    #endif
                }
                .padding(.vertical, 2)
            }

            if let summary = vault.lastImportSummary {
                Text(
                    "Imported \(summary.newLogins) new logins, \(summary.updatedLogins) updated, \(summary.totpCount) TOTP codes, and \(summary.newPasskeys) passkeys from \(summary.exporterDisplayName)."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let error = vault.importError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func policySection(space: SpaceModel, vault: OhmAgentVaultController) -> some View {
        let defaultBinding = Binding<VaultAgentPolicy>(
            get: { vault.spaceDefaultPolicy(for: space.id) },
            set: { newValue in
                vault.setSpaceDefaultPolicy(newValue, for: space.id)
                Task { await reload(for: space) }
            }
        )
        Section("Agent Access Policy") {
            Picker("Space Default", selection: defaultBinding) {
                ForEach(VaultAgentPolicy.allCases, id: \.self) { policy in
                    Text(policy.title).tag(policy)
                }
            }
            Text(vault.spaceDefaultPolicy(for: space.id).summary)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Private Spaces are always blocked from agentic vault operations.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func credentialsSection(space: SpaceModel, vault: OhmAgentVaultController) -> some View {
        let isCurrentSpaceLoaded = loadedSpaceID == space.id
        let visibleSummaries = isCurrentSpaceLoaded ? summaries : []
        Section("Saved Credentials & Passkeys (\(visibleSummaries.count))") {
            if (isLoading || !isCurrentSpaceLoaded) && visibleSummaries.isEmpty {
                ProgressView()
            } else if visibleSummaries.isEmpty {
                Text("No saved logins or passkeys in \(space.settings.name).")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(visibleSummaries) { item in
                    HStack(spacing: 10) {
                        Image(systemName: item.hasPasskey ? "person.badge.key.fill" : "key.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.rpId ?? item.origin)
                                .font(.body)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                if !item.username.isEmpty {
                                    Text(item.username)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if item.hasTOTP {
                                    Text("TOTP")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                                if item.hasPasskey {
                                    Text("Passkey")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        let spaceDefault = vault.spaceDefaultPolicy(for: space.id)
                        Picker(
                            "Agent Policy",
                            selection: Binding<VaultAgentPolicy?>(
                                get: { vault.credentialPolicyOverride(for: item.id, in: space.id) },
                                set: { newPolicy in
                                    vault.setCredentialPolicy(newPolicy, for: item.id, in: space.id)
                                    Task { await reload(for: space) }
                                }
                            )
                        ) {
                            Text("Default (\(spaceDefault.title))").tag(Optional<VaultAgentPolicy>.none)
                            Divider()
                            ForEach(VaultAgentPolicy.allCases, id: \.self) { policy in
                                Text(policy.title).tag(Optional(policy))
                            }
                        }
                        .labelsHidden()
                        #if os(macOS)
                            .frame(width: 150)
                        #else
                            .pickerStyle(.menu)
                            .fixedSize(horizontal: true, vertical: false)
                        #endif
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func auditSection(space: SpaceModel) -> some View {
        let visibleEntries = loadedSpaceID == space.id ? auditEntries : []
        Section("Recent Agent Vault Activity") {
            if visibleEntries.isEmpty {
                Text("No agent vault activity recorded yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(visibleEntries.prefix(20)) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("\(auditActionTitle(entry.action)) · \(auditOutcomeTitle(entry.outcome))")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Text(entry.timestamp, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text("\(entry.rpId ?? entry.origin) (\(entry.actor))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    // MARK: - Actions - Data

    private func reload(for targetSpace: SpaceModel? = nil) async {
        if let targetSpace, selectedSpace?.id != targetSpace.id { return }
        reloadGeneration &+= 1
        let generation = reloadGeneration
        guard let space = targetSpace ?? selectedSpace, let vault else {
            summaries = []
            auditEntries = []
            loadedSpaceID = nil
            isLoading = false
            return
        }
        guard !spaceAccess.isLocked(space) else {
            summaries = []
            auditEntries = []
            loadedSpaceID = nil
            isLoading = false
            return
        }
        if loadedSpaceID != space.id {
            summaries = []
            auditEntries = []
            loadedSpaceID = nil
        }
        isLoading = true
        defer {
            if !Task.isCancelled, reloadGeneration == generation, selectedSpace?.id == space.id {
                isLoading = false
            }
        }
        let nextSummaries = (try? await vault.listSummaries(in: space.id, browser: browser)) ?? []
        let recentEntries = await vault.auditLog.recent(limit: 500)
        guard !Task.isCancelled,
            reloadGeneration == generation,
            selectedSpace?.id == space.id,
            !spaceAccess.isLocked(space)
        else {
            return
        }
        summaries = nextSummaries
        auditEntries = Array(recentEntries.filter { $0.spaceID == space.id }.prefix(25))
        loadedSpaceID = space.id
    }

    private func commitImport(space: SpaceModel, vault: OhmAgentVaultController) async {
        do {
            let summary = try await vault.commitPendingImport(into: space.id, browser: browser)
            statusMessage = String(
                localized: "Imported \(summary.totalNewOrUpdated) items into \(space.settings.name).")
            await reload(for: space)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func auditActionTitle(_ action: VaultAuditEntry.Action) -> String {
        switch action {
        case .list: String(localized: "Listed credentials")
        case .fillPassword: String(localized: "Filled password")
        case .fillTOTP: String(localized: "Filled verification code")
        case .signPasskey: String(localized: "Signed passkey")
        case .createPasskey: String(localized: "Created passkey")
        case .importCXF: String(localized: "Imported credentials")
        }
    }

    private func auditOutcomeTitle(_ outcome: VaultAuditEntry.Outcome) -> String {
        switch outcome {
        case .allowed: String(localized: "Allowed")
        case .denied: String(localized: "Denied")
        case .failed: String(localized: "Failed")
        }
    }
}
