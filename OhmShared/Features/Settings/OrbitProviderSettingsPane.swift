import OhmCore
import SwiftUI

#if os(macOS)
    import OhmAgentRuntime

    // MARK: - Types

    enum ProviderField: Hashable {
        case displayName
        case customPath
        case customArgs
        case homePath
        case gcpProject
        case gcpLocation
        case apiKey

        func patch(from raw: String, provider: RemoteProviderStatus) -> RemoteProviderSettingsPatch? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            switch self {
            case .displayName:
                guard trimmed != (provider.displayNameOverride ?? provider.title) else { return nil }
                let next = (trimmed.isEmpty || trimmed == provider.title) ? "" : trimmed
                return RemoteProviderSettingsPatch(providerID: provider.id, displayNameOverride: next)
            case .customPath:
                guard trimmed != (provider.customBinaryPath ?? "") else { return nil }
                return RemoteProviderSettingsPatch(providerID: provider.id, customBinaryPath: trimmed)
            case .customArgs:
                let parsed = ProviderDraft.parseArguments(raw)
                guard parsed != (provider.customArguments ?? []) else { return nil }
                return RemoteProviderSettingsPatch(providerID: provider.id, customArguments: parsed)
            case .homePath:
                guard trimmed != (provider.homePath ?? "") else { return nil }
                return RemoteProviderSettingsPatch(providerID: provider.id, homePath: trimmed)
            case .gcpProject:
                guard trimmed != (provider.gcpProject ?? "") else { return nil }
                return RemoteProviderSettingsPatch(providerID: provider.id, gcpProject: trimmed)
            case .gcpLocation:
                guard trimmed != (provider.gcpLocation ?? "") else { return nil }
                return RemoteProviderSettingsPatch(providerID: provider.id, gcpLocation: trimmed)
            case .apiKey:
                return nil
            }
        }
    }

    enum ProviderAuthState: String {
        case authenticated
        case configured
        case unauthenticated
        case unknown

        init(_ raw: String) {
            self = ProviderAuthState(rawValue: raw) ?? .unknown
        }

        func dotColor(isInstalled: Bool, isEnabled: Bool) -> Color {
            if !isInstalled { return OhmStatusTone.danger.color.opacity(0.85) }
            if !isEnabled { return .secondary.opacity(0.55) }
            switch self {
            case .authenticated: return OhmStatusTone.success.color
            case .configured, .unauthenticated: return OhmStatusTone.warning.color
            case .unknown: return .secondary.opacity(0.65)
            }
        }

        func detailCaption(for provider: RemoteProviderStatus) -> String {
            if !provider.isInstalled {
                return provider.signInHint.map { "Not installed · \($0)" } ?? "Not installed"
            }
            if !provider.isEnabled { return "Disabled" }
            switch self {
            case .authenticated:
                return provider.authDetail.flatMap { $0.isEmpty ? nil : "Authenticated · \($0)" } ?? "Authenticated"
            case .configured:
                return provider.authDetail.flatMap { $0.isEmpty ? nil : "Configured · \($0)" } ?? "Configured"
            case .unauthenticated:
                return provider.signInHint.map { "Not signed in · \($0)" } ?? "Not signed in"
            case .unknown:
                return provider.baseKindID == "antigravity" ? "Installed · Sign-in not checked" : "Installed"
            }
        }
    }

    struct ProviderDraft {
        // MARK: - Variables

        var values: [ProviderField: String] = [:]
        var authCode = ""
        var antigravityMethod = AntigravityAuthMethod.oauthPersonal.rawValue
        var codexSignInMethod = "chatgpt"
        var claudeSignInMethod = "claudeai"

        subscript(_ field: ProviderField) -> String {
            get { values[field, default: ""] }
            set { values[field] = newValue }
        }

        // MARK: - Actions - Mutations

        mutating func load(from provider: RemoteProviderStatus) {
            values = [
                .displayName: provider.displayNameOverride ?? provider.title,
                .customPath: provider.customBinaryPath ?? "",
                .customArgs: (provider.customArguments ?? []).joined(separator: " "),
                .homePath: provider.homePath ?? "",
                .gcpProject: provider.gcpProject ?? "",
                .gcpLocation: provider.gcpLocation ?? "",
            ]
            authCode = ""
            antigravityMethod = provider.authMethod ?? AntigravityAuthMethod.oauthPersonal.rawValue
        }

        mutating func clear() {
            values.removeAll()
            authCode = ""
        }

        mutating func takeAuthCode() -> String {
            defer { authCode = "" }
            return authCode
        }

        // MARK: - Actions - Queries

        func trimmed(_ field: ProviderField) -> String {
            self[field].trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func selectedAuthMethod(for provider: RemoteProviderStatus) -> String {
            switch provider.baseKindID {
            case "antigravity": antigravityMethod
            case "codex": codexSignInMethod
            case "claude": claudeSignInMethod
            default: ""
            }
        }

        static func parseArguments(_ raw: String) -> [String] {
            raw.split(whereSeparator: \.isWhitespace).map(String.init)
        }
    }

    // MARK: - OrbitProviderSettingsPane

    /// macOS provider configuration pane supporting per-Mac scoping, auth flows,
    /// custom ACP entries, and field-level focus-commit drafts.
    struct OrbitProviderSettingsPane: View {
        // MARK: - Variables

        let ask: AskSessionStore
        let deviceLink: DeviceLinkSessionStore?

        @State private var settingsScope: ProviderSettingsScope = .thisMac
        @State private var scopeRevision: UInt64 = 0
        @State private var snapshotScope: ProviderSettingsScope?
        @State private var providerSnapshot: RemoteProviderSettingsSnapshot?
        @State private var selectedProviderID = "codex"
        @State private var isCheckingProviders = false
        @State private var scopeNotice: String?
        @State private var credentialSaveError: String?
        @State private var draft = ProviderDraft()
        @State private var authController = ProviderAuthController()
        @State private var isPreparingAuth = false
        @State private var pendingSignOutProvider: RemoteProviderStatus?
        @State private var showsCustomACPSheet = false
        @State private var customACPName = ""
        @State private var customACPBinary = ""
        @State private var customACPArgs = ""
        @FocusState private var focusedField: ProviderField?

        // MARK: - Body

        var body: some View {
            VStack(alignment: .leading, spacing: 22) {
                if let deviceLink, ProviderSettingsScope.showsScopeBar(linkedMacCount: deviceLink.pairedMacs.count) {
                    machineScopeBar(deviceLink: deviceLink)
                }
                providersSection
            }
            .task {
                if ask.providers.isEmpty { await ask.refreshProviders() }
                await loadProviderSettings(forceRefresh: false)
            }
            .onDisappear { authController.cancel() }
        }

        // MARK: - Actions - Scope

        private func machineScopeBar(deviceLink: DeviceLinkSessionStore) -> some View {
            let scope = scopePresentation(deviceLink: deviceLink)
            return VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Applying settings on").font(.system(size: 12)).foregroundStyle(.secondary)
                    Menu {
                        Group {
                            Button {
                                selectScope(.thisMac)
                            } label: {
                                Label("This Mac", systemImage: "laptopcomputer")
                            }
                            ForEach(deviceLink.pairedMacs) { mac in
                                Button {
                                    selectScope(.linkedMac(mac.id))
                                } label: {
                                    Label(mac.isReachable ? mac.name : "\(mac.name) (Offline)", systemImage: mac.symbol)
                                }
                            }
                            Divider()
                            Button {
                                selectScope(.allMacs)
                            } label: {
                                Label("All Macs", systemImage: "laptopcomputer.and.ipad")
                            }
                        }
                        .labelStyle(.titleAndIcon)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: scope.symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(
                                .secondary)
                            Text(scope.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(
                                .tertiary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05))
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(
                                Color.primary.opacity(0.12), lineWidth: 0.5)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    Spacer(minLength: 0)
                }
                if let scopeNotice {
                    Text(scopeNotice).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            .onChange(of: deviceLink.pairedMacs.map(\.id)) { _, ids in
                if case .linkedMac(let id) = settingsScope, !ids.contains(id) {
                    selectScope(.thisMac)
                } else if ids.isEmpty && settingsScope != .thisMac {
                    selectScope(.thisMac)
                }
            }
        }

        private func scopePresentation(deviceLink: DeviceLinkSessionStore) -> (title: String, symbol: String) {
            switch settingsScope {
            case .thisMac: (String(localized: "This Mac"), "laptopcomputer")
            case .linkedMac(let id):
                (
                    deviceLink.pairedMacs.first(where: { $0.id == id })?.name ?? String(localized: "Linked Mac"),
                    deviceLink.pairedMacs.first(where: { $0.id == id })?.symbol ?? "desktopcomputer"
                )
            case .allMacs: (String(localized: "All Macs"), "laptopcomputer.and.ipad")
            }
        }

        private func selectScope(_ next: ProviderSettingsScope) {
            guard settingsScope != next else { return }
            settingsScope = next
            scopeRevision &+= 1
            snapshotScope = nil
            providerSnapshot = nil
            scopeNotice = nil
            focusedField = nil
            draft.clear()
            authController.cancel()
            isCheckingProviders = true
            let revision = scopeRevision
            Task { await loadProviderSettings(scope: next, revision: revision, forceRefresh: false) }
        }

        // MARK: - Actions - Providers

        @ViewBuilder
        private var providersSection: some View {
            let providers = providerSnapshot?.providers ?? []
            let catalog = providerSnapshot?.catalog ?? LocalProviderSettingsService.catalogEntries
            let selected = providers.first(where: { $0.id == selectedProviderID }) ?? providers.first

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Text("Providers").font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
                    Menu {
                        addProviderMenuItems(catalog: catalog)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Add provider")
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Button {
                            Task { await loadProviderSettings(forceRefresh: true) }
                        } label: {
                            HStack(spacing: 5) {
                                if isCheckingProviders {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .medium))
                                }
                                Text(checkedCaption(now: context.date)).font(.system(size: 12))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(isCheckingProviders)
                    }
                }

                OrbitSettingsCard {
                    if providers.isEmpty {
                        VStack(spacing: 0) {
                            OrbitSettingsRow(spacing: 10, verticalPadding: 14) {
                                if isCheckingProviders {
                                    ProgressView().controlSize(.small)
                                    Text("Checking providers…").font(.system(size: 13)).foregroundStyle(.secondary)
                                } else {
                                    Text(scopeNotice ?? String(localized: "No local providers detected."))
                                        .font(.system(size: 13)).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            OrbitSettingsDivider()
                            addProviderRow(catalog: catalog)
                        }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                                    if index > 0 { OrbitSettingsDivider(opacity: 0.45) }
                                    providerRow(provider, isSelected: selected?.id == provider.id)
                                }
                                Spacer(minLength: 0)
                                OrbitSettingsDivider()
                                addProviderRow(catalog: catalog)
                            }
                            .frame(width: 224)
                            .frame(maxHeight: .infinity, alignment: .top)

                            if let selected {
                                providerDetailCard(selected)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                    .overlay(alignment: .leading) {
                                        Rectangle()
                                            .fill(OrbitSettingsPlatform.separatorColor.opacity(0.55))
                                            .frame(width: 0.5)
                                    }
                            }
                        }
                    }
                }
            }
            .sheet(isPresented: $showsCustomACPSheet) { customACPProviderSheet }
            .confirmationDialog(
                "Sign out of \(pendingSignOutProvider?.title ?? "")?",
                isPresented: Binding(
                    get: { pendingSignOutProvider != nil }, set: { if !$0 { pendingSignOutProvider = nil } }),
                titleVisibility: .visible
            ) {
                if let provider = pendingSignOutProvider {
                    Button("Sign out", role: .destructive) {
                        pendingSignOutProvider = nil
                        performSignOut(for: provider)
                    }
                }
                Button("Cancel", role: .cancel) { pendingSignOutProvider = nil }
            } message: {
                if let provider = pendingSignOutProvider {
                    Text(
                        "Sign out of \(provider.title)? This signs out of the \(provider.title) CLI everywhere on this Mac unless a separate config directory is set."
                    )
                }
            }
        }

        private func addProviderMenuItems(catalog: [RemoteProviderCatalogEntry]) -> some View {
            Group {
                ForEach(catalog) { entry in
                    Button {
                        addProvider(
                            RemoteProviderSettingsPatch(addProviderKindID: entry.id),
                            scope: snapshotScope ?? settingsScope,
                            fallbackID: entry.id
                        )
                    } label: {
                        Label(entry.title, systemImage: entry.symbol)
                    }
                }
                Divider()
                Button {
                    customACPName = ""
                    customACPBinary = ""
                    customACPArgs = ""
                    showsCustomACPSheet = true
                } label: {
                    Label("Custom ACP…", systemImage: "terminal")
                }
            }
            .labelStyle(.titleAndIcon)
        }

        private func addProviderRow(catalog: [RemoteProviderCatalogEntry]) -> some View {
            OrbitSettingsRow(spacing: 0, verticalPadding: 11) {
                Menu {
                    addProviderMenuItems(catalog: catalog)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, alignment: .center)
                        Text("Add provider").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer(minLength: 0)
            }
        }

        private var customACPProviderSheet: some View {
            VStack(alignment: .leading, spacing: 14) {
                Text("Add Custom ACP Provider").font(.system(size: 14, weight: .semibold))
                Form {
                    TextField("Display name", text: $customACPName, prompt: Text("My ACP Agent"))
                    TextField("CLI binary path", text: $customACPBinary, prompt: Text("/usr/local/bin/my-agent"))
                        .font(.system(size: 12, design: .monospaced))
                    TextField("Arguments (optional)", text: $customACPArgs, prompt: Text("acp"))
                        .font(.system(size: 12, design: .monospaced))
                }
                .formStyle(.grouped)
                HStack {
                    Spacer()
                    Button("Cancel") { showsCustomACPSheet = false }.keyboardShortcut(.cancelAction)
                    Button("Add") {
                        let name = customACPName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let binary = customACPBinary.trimmingCharacters(in: .whitespacesAndNewlines)
                        showsCustomACPSheet = false
                        addProvider(
                            RemoteProviderSettingsPatch(
                                isEnabled: true,
                                displayNameOverride: name.isEmpty ? nil : name,
                                customBinaryPath: binary,
                                customArguments: ProviderDraft.parseArguments(customACPArgs),
                                addProviderKindID: "custom"
                            ),
                            scope: nil,
                            fallbackID: nil
                        )
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(customACPBinary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(16)
            .frame(width: 400)
        }

        private func addProvider(
            _ patch: RemoteProviderSettingsPatch, scope: ProviderSettingsScope?, fallbackID: String?
        ) {
            let requestedScope = scope ?? snapshotScope ?? settingsScope
            Task {
                let beforeIDs = Set(providerSnapshot?.providers.map(\.id) ?? [])
                await applyPatch(patch, scope: requestedScope)
                guard settingsScope == requestedScope else { return }
                let target =
                    providerSnapshot?.providers.first(where: { !beforeIDs.contains($0.id) })
                    ?? fallbackID.flatMap { id in providerSnapshot?.providers.first(where: { $0.id == id }) }
                if let target { selectProvider(target) }
            }
        }

        private func selectProvider(_ provider: RemoteProviderStatus) {
            selectedProviderID = provider.id
            draft.load(from: provider)
            credentialSaveError = nil
            authController.resetIfIdle(for: provider.id)
        }

        private func statusDot(for provider: RemoteProviderStatus, size: CGFloat) -> some View {
            Circle()
                .fill(
                    ProviderAuthState(provider.authStatus).dotColor(
                        isInstalled: provider.isInstalled, isEnabled: provider.isEnabled)
                )
                .frame(width: size, height: size)
        }

        private func providerRow(_ provider: RemoteProviderStatus, isSelected: Bool) -> some View {
            HStack(spacing: 8) {
                Button {
                    selectProvider(provider)
                } label: {
                    HStack(spacing: 8) {
                        OrbitProviderIcon(
                            providerID: provider.baseKindID,
                            fallbackSymbol: provider.symbol,
                            size: 16,
                            muted: !(provider.isEnabled && provider.isInstalled)
                        )
                        .frame(width: 18, alignment: .center)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(provider.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(provider.isEnabled && provider.isInstalled ? .primary : .secondary)
                                    .lineLimit(1)
                                if let version = provider.version {
                                    Text(version).font(.system(size: 10, design: .monospaced)).foregroundStyle(
                                        .tertiary
                                    )
                                    .lineLimit(1)
                                }
                            }
                            HStack(spacing: 5) {
                                statusDot(for: provider, size: 6)
                                Text(provider.compactStatusLine).font(.system(size: 11)).foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.leading, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                Toggle(
                    "Enable \(provider.title)",
                    isOn: Binding(
                        get: { provider.isEnabled && provider.isInstalled },
                        set: { sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, isEnabled: $0)) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!provider.isInstalled && provider.customBinaryPath == nil)
                .padding(.trailing, 12)
            }
            .background { if isSelected { Rectangle().fill(Color.primary.opacity(0.065)) } }
        }

        private func providerDetailCard(_ provider: RemoteProviderStatus) -> some View {
            let activeModel =
                provider.models.first(where: { $0.id == provider.defaultModelID })
                ?? provider.models.first(where: \.isDefault)
                ?? provider.models.first
            let hasOverrides =
                provider.displayNameOverride != nil || provider.defaultModelID != nil
                || provider.defaultEffortID != nil || provider.customBinaryPath?.isEmpty == false
                || provider.customArguments?.isEmpty == false || provider.homePath?.isEmpty == false
                || (provider.authMethod?.isEmpty == false && provider.baseKindID != "antigravity")
                || provider.gcpProject?.isEmpty == false || provider.gcpLocation?.isEmpty == false
                || provider.hasAPIKey
            let supportsInAppAuth =
                settingsScope == .thisMac && ["antigravity", "codex", "claude"].contains(provider.baseKindID)

            return VStack(alignment: .leading, spacing: 0) {
                OrbitSettingsRow(spacing: 10, verticalPadding: 12) {
                    OrbitProviderIcon(providerID: provider.baseKindID, fallbackSymbol: provider.symbol, size: 16)
                        .frame(width: 20, alignment: .center)
                    Text(provider.title).font(.system(size: 13.5, weight: .semibold))
                    Spacer()
                    if let version = provider.version {
                        Text(version).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                    if hasOverrides {
                        OrbitSettingsResetButton(help: "Reset overrides for \(provider.title)") {
                            sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, resetProvider: true))
                        }
                    }
                    if provider.isRemovable {
                        Button {
                            sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, removeProvider: true))
                        } label: {
                            Image(systemName: "trash").font(.system(size: 11.5, weight: .medium)).foregroundStyle(
                                .secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(provider.title)")
                    }
                }

                OrbitSettingsDivider()
                OrbitSettingsRow(verticalPadding: 11) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Status").font(.system(size: 13, weight: .medium))
                        HStack(spacing: 6) {
                            statusDot(for: provider, size: 6.5)
                            Text(ProviderAuthState(provider.authStatus).detailCaption(for: provider))
                                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 12)
                    Button("Recheck") { Task { await loadProviderSettings(forceRefresh: true) } }
                        .controlSize(.small)
                        .disabled(isCheckingProviders)
                }

                if supportsInAppAuth {
                    OrbitSettingsDivider()
                    providerAuthSection(provider)
                }

                OrbitSettingsDivider()
                fieldRow(
                    .displayName, title: "Display name", placeholder: provider.title, provider: provider, mono: false)

                if !provider.models.isEmpty {
                    OrbitSettingsDivider()
                    pickerRow(
                        title: "Default model",
                        width: 240,
                        selection: Binding(
                            get: { activeModel?.id ?? "" },
                            set: { nextID in
                                let chosen = provider.models.first(where: { $0.id == nextID })
                                sendPatch(
                                    RemoteProviderSettingsPatch(
                                        providerID: provider.id,
                                        defaultModelID: nextID,
                                        defaultEffortID: chosen?.defaultEffortID
                                    )
                                )
                            }
                        )
                    ) {
                        ForEach(provider.models) { model in Text(model.title).tag(model.id) }
                    }
                }

                if let activeModel, activeModel.efforts.count > 1 {
                    OrbitSettingsDivider()
                    pickerRow(
                        title: "Effort",
                        width: 180,
                        selection: Binding(
                            get: { provider.defaultEffortID ?? activeModel.defaultEffortID ?? "" },
                            set: {
                                sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, defaultEffortID: $0))
                            }
                        )
                    ) {
                        ForEach(activeModel.efforts) { effort in Text(effort.title).tag(effort.id) }
                    }
                }

                if provider.baseKindID == "codex" || provider.baseKindID == "claude" {
                    OrbitSettingsDivider()
                    fieldRow(
                        .homePath,
                        title: "Config directory",
                        subtitle: provider.baseKindID == "codex" ? "CODEX_HOME" : "CLAUDE_CONFIG_DIR",
                        placeholder: provider.baseKindID == "codex" ? "~/.codex" : "~/.claude",
                        provider: provider,
                        resetHelp: "Use default config directory",
                        showsReset: !draft[.homePath].isEmpty || provider.homePath != nil,
                        helpText: HarnessDiscovery.expandTildePath(draft[.homePath]) ?? "",
                        onReset: { resetField(.homePath, for: provider) }
                    )
                }

                OrbitSettingsDivider()
                fieldRow(
                    .customPath,
                    title: "CLI path",
                    placeholder: provider.detectedBinaryPath ?? "Auto-detected from PATH",
                    provider: provider,
                    resetHelp: "Use auto-detected CLI path",
                    showsReset: !draft[.customPath].isEmpty || provider.customBinaryPath != nil,
                    helpText: HarnessDiscovery.expandTildePath(draft[.customPath]) ?? provider.detectedBinaryPath ?? "",
                    onReset: { resetField(.customPath, for: provider) }
                )

                if provider.supportsCustomArguments {
                    OrbitSettingsDivider()
                    fieldRow(
                        .customArgs,
                        title: "Arguments",
                        placeholder: provider.defaultArguments.isEmpty
                            ? "None" : provider.defaultArguments.joined(separator: " "),
                        provider: provider
                    )
                }
            }
            .onChange(of: focusedField) { previous, next in
                if let previous, previous != next { commitFocusedField(previous, for: provider) }
            }
        }

        // MARK: - Actions - Auth

        @ViewBuilder
        private func providerAuthSection(_ provider: RemoteProviderStatus) -> some View {
            let isActiveHere = authController.activeProviderID == provider.id
            let isBusyHere = isActiveHere && authController.isBusy
            let isAnyAuthBusy = authController.isBusy || isPreparingAuth
            let authState = ProviderAuthState(provider.authStatus)
            let isSignedIn = authState == .authenticated
            let hasCredential = isSignedIn || authState == .configured
            let agyMethod = AntigravityAuthMethod(rawValue: draft.antigravityMethod) ?? .oauthPersonal

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("Account").font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 12)
                    authMethodPicker(for: provider, disabled: isAnyAuthBusy)
                }

                if provider.baseKindID == "antigravity" && agyMethod.supportsAPIKey {
                    HStack(spacing: 8) {
                        Text("API key").font(.system(size: 12.5)).foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        if provider.hasAPIKey && draft[.apiKey].isEmpty {
                            Button("Clear") {
                                sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, apiKey: ""))
                            }
                            .controlSize(.small)
                            .disabled(isAnyAuthBusy)
                        }
                        SecureField(provider.hasAPIKey ? "Saved" : "Enter API key", text: draftBinding(.apiKey))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 220)
                            .focused($focusedField, equals: .apiKey)
                            .onSubmit { commitAPIKey(for: provider) }
                        if !draft.trimmed(.apiKey).isEmpty {
                            Button("Save") { commitAPIKey(for: provider) }.controlSize(.small).disabled(isAnyAuthBusy)
                        }
                    }
                }

                if provider.baseKindID == "antigravity" && agyMethod.supportsGCP {
                    fieldRow(
                        .gcpProject, title: "GCP project", placeholder: "my-gcp-project", provider: provider,
                        compact: true)
                    fieldRow(
                        .gcpLocation, title: "GCP location", placeholder: "us-central1", provider: provider,
                        compact: true)
                }

                HStack(spacing: 8) {
                    if isBusyHere {
                        ProgressView().controlSize(.small)
                        if let status = authController.statusMessage {
                            Text(status).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        if let url = authController.authorizationURL {
                            Button("Open browser") { authController.openAuthorizationURL() }.controlSize(.small)
                            Button {
                                OrbitSettingsPlatform.copyToPasteboard(url.absoluteString)
                            } label: {
                                Image(systemName: "doc.on.doc").font(.system(size: 11))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Copy sign-in link")
                        }
                        Button("Cancel") { authController.cancel() }.controlSize(.small)
                    } else {
                        let primaryTitle =
                            (provider.baseKindID == "antigravity" && !agyMethod.usesBrowser)
                            ? (hasCredential ? String(localized: "Reconnect") : String(localized: "Connect"))
                            : (isSignedIn ? String(localized: "Change account") : String(localized: "Sign in"))
                        Button(primaryTitle) { startSignIn(for: provider) }
                            .controlSize(.small)
                            .disabled(!provider.isInstalled || !provider.isEnabled || isAnyAuthBusy)
                        if hasCredential {
                            let isAgyKey =
                                provider.baseKindID == "antigravity" && agyMethod.supportsAPIKey && provider.hasAPIKey
                            Button(isAgyKey ? "Remove key" : "Sign out") { requestSignOut(for: provider) }
                                .controlSize(.small)
                                .disabled(isAnyAuthBusy)
                        }
                        Spacer(minLength: 0)
                    }
                }

                if isBusyHere && authController.acceptsInput {
                    HStack(spacing: 8) {
                        Group {
                            if authController.inputKind == .apiKey {
                                SecureField(authController.inputPrompt ?? "API key", text: $draft.authCode)
                            } else {
                                TextField(authController.inputPrompt ?? "Paste code", text: $draft.authCode)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit { authController.submitInput(draft.takeAuthCode()) }
                        Button("Connect") { authController.submitInput(draft.takeAuthCode()) }
                            .controlSize(.small)
                            .disabled(draft.authCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                authFeedback(isActiveHere: isActiveHere, isBusyHere: isBusyHere)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }

        @ViewBuilder
        private func authMethodPicker(for provider: RemoteProviderStatus, disabled: Bool) -> some View {
            switch provider.baseKindID {
            case "antigravity":
                Picker(
                    "",
                    selection: Binding(
                        get: { draft.antigravityMethod },
                        set: { next in
                            draft.antigravityMethod = next
                            sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, authMethod: next))
                        }
                    )
                ) {
                    ForEach(AntigravityAuthMethod.allCases) { method in
                        Label(method.title, systemImage: method.symbol).tag(method.rawValue)
                    }
                    .labelStyle(.titleAndIcon)
                }
                .labelsHidden()
                .frame(width: 220, alignment: .trailing)
                .disabled(disabled)
            case "codex":
                Picker("", selection: $draft.codexSignInMethod) {
                    Label("ChatGPT", systemImage: "person.crop.circle").tag("chatgpt")
                    Label("API key", systemImage: "key").tag("apiKey")
                }
                .labelsHidden()
                .frame(width: 150, alignment: .trailing)
                .disabled(disabled)
            case "claude":
                Picker("", selection: $draft.claudeSignInMethod) {
                    Label("Claude.ai", systemImage: "person.crop.circle").tag("claudeai")
                    Label("Console", systemImage: "key").tag("console")
                    Label("SSO", systemImage: "building.2").tag("sso")
                }
                .labelsHidden()
                .frame(width: 150, alignment: .trailing)
                .disabled(disabled)
            default:
                EmptyView()
            }
        }

        @ViewBuilder
        private func authFeedback(isActiveHere: Bool, isBusyHere: Bool) -> some View {
            if let message = credentialSaveError ?? (isActiveHere ? authController.errorMessage : nil) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                    Text(message).font(.system(size: 11.5))
                }
                .foregroundStyle(OhmStatusTone.danger.color)
            } else if isActiveHere, !isBusyHere, authController.phase == .succeeded,
                let msg = authController.statusMessage
            {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(
                        OhmStatusTone.success.color)
                    Text(msg).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        }

        private func requestSignOut(for provider: RemoteProviderStatus) {
            guard !isPreparingAuth && !authController.isBusy else { return }
            let isSharedCLI =
                (provider.baseKindID == "codex" || provider.baseKindID == "claude")
                && HarnessDiscovery.expandTildePath(provider.homePath) == nil
            if isSharedCLI { pendingSignOutProvider = provider } else { performSignOut(for: provider) }
        }

        private func performSignOut(for provider: RemoteProviderStatus) {
            guard !isPreparingAuth && !authController.isBusy else { return }
            let method = draft.selectedAuthMethod(for: provider)
            if provider.baseKindID == "antigravity",
                AntigravityAuthMethod(rawValue: method)?.supportsAPIKey == true
            {
                updateAPIKey(
                    "",
                    for: provider,
                    scope: nil,
                    failureMessage: String(localized: "Could not remove credentials. Try again.")
                )
                return
            }
            authController.signOut(
                providerID: provider.id,
                baseKindID: provider.baseKindID,
                executablePath: HarnessDiscovery.expandTildePath(provider.customBinaryPath)
                    ?? provider.detectedBinaryPath,
                method: method,
                homePath: HarnessDiscovery.expandTildePath(provider.homePath)
            ) {
                await loadProviderSettings(forceRefresh: true)
                await ask.refreshProviders()
            }
        }

        private func startSignIn(for provider: RemoteProviderStatus) {
            guard !isPreparingAuth && !authController.isBusy,
                let executablePath = HarnessDiscovery.expandTildePath(provider.customBinaryPath)
                    ?? provider.detectedBinaryPath
            else { return }
            isPreparingAuth = true
            draft.authCode = ""
            credentialSaveError = nil
            let method = draft.selectedAuthMethod(for: provider)
            let pendingAPIKey = draft.trimmed(.apiKey)
            let pendingProject = draft.trimmed(.gcpProject)
            let pendingLocation = draft.trimmed(.gcpLocation)
            let hasSavedAPIKey = provider.baseKindID == "antigravity" && provider.hasAPIKey

            Task {
                defer { isPreparingAuth = false }
                if provider.baseKindID == "antigravity" {
                    var patch = RemoteProviderSettingsPatch(providerID: provider.id, authMethod: method)
                    if !pendingAPIKey.isEmpty { patch.apiKey = pendingAPIKey }
                    if !pendingProject.isEmpty { patch.gcpProject = pendingProject }
                    if !pendingLocation.isEmpty { patch.gcpLocation = pendingLocation }
                    guard await applyPatch(patch) else {
                        credentialSaveError = scopeNotice ?? String(localized: "Could not save credentials. Try again.")
                        return
                    }
                    if !pendingAPIKey.isEmpty { draft[.apiKey] = "" }
                }
                authController.startSignIn(
                    ProviderAuthController.SignInRequest(
                        providerID: provider.id,
                        baseKindID: provider.baseKindID,
                        executablePath: executablePath,
                        method: method,
                        homePath: HarnessDiscovery.expandTildePath(provider.homePath),
                        gcpProject: pendingProject.isEmpty ? provider.gcpProject : pendingProject,
                        gcpLocation: pendingLocation.isEmpty ? provider.gcpLocation : pendingLocation,
                        apiKey: pendingAPIKey.isEmpty ? nil : pendingAPIKey,
                        hasSavedAPIKey: hasSavedAPIKey
                    )
                ) {
                    await loadProviderSettings(forceRefresh: true)
                    await ask.refreshProviders()
                }
            }
        }

        // MARK: - Actions - Field Helpers

        private func draftBinding(_ field: ProviderField) -> Binding<String> {
            Binding(get: { draft[field] }, set: { draft[field] = $0 })
        }

        private func resetField(_ field: ProviderField, for provider: RemoteProviderStatus) {
            draft[field] = ""
            if let patch = field.patch(from: "", provider: provider) {
                sendPatch(patch)
            }
        }

        @ViewBuilder
        private func fieldRow(
            _ field: ProviderField,
            title: LocalizedStringKey,
            subtitle: String? = nil,
            placeholder: String,
            provider: RemoteProviderStatus,
            mono: Bool = true,
            compact: Bool = false,
            resetHelp: LocalizedStringKey? = nil,
            showsReset: Bool = false,
            helpText: String = "",
            onReset: (() -> Void)? = nil
        ) -> some View {
            let content = HStack(spacing: showsReset || compact ? 8 : 12) {
                if let subtitle {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 13, weight: .medium))
                        Text(subtitle).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                } else {
                    Text(title)
                        .font(.system(size: compact ? 12.5 : 13, weight: compact ? .regular : .medium))
                        .foregroundStyle(compact ? .secondary : .primary)
                }
                Spacer(minLength: 12)
                if showsReset, let resetHelp, let onReset {
                    OrbitSettingsResetButton(help: resetHelp, action: onReset)
                }
                TextField(placeholder, text: draftBinding(field))
                    .textFieldStyle(.roundedBorder)
                    .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 12.5))
                    .frame(width: compact ? 220 : 240)
                    .focused($focusedField, equals: field)
                    .help(helpText)
                    .onSubmit { commitFocusedField(field, for: provider) }
            }
            if compact { content } else { content.padding(.horizontal, 16).padding(.vertical, 10) }
        }

        private func pickerRow<Content: View>(
            title: LocalizedStringKey,
            width: CGFloat,
            selection: Binding<String>,
            @ViewBuilder content: @escaping () -> Content
        ) -> some View {
            OrbitSettingsRow {
                Text(title).font(.system(size: 13, weight: .medium))
                Spacer(minLength: 12)
                Picker("", selection: selection, content: content).labelsHidden().frame(
                    width: width, alignment: .trailing)
            }
        }

        private func checkedCaption(now: Date) -> String {
            if isCheckingProviders { return String(localized: "Checking…") }
            guard let checkedAt = providerSnapshot?.checkedAt else { return String(localized: "Refresh") }
            let seconds = max(0, Int(now.timeIntervalSince(checkedAt)))
            if seconds < 60 { return String(localized: "Checked just now") }
            let minutes = seconds / 60
            return minutes < 60
                ? String(localized: "Checked \(minutes)m ago") : String(localized: "Checked \(minutes / 60)h ago")
        }

        // MARK: - Actions - Data

        private func commitFocusedField(_ field: ProviderField, for provider: RemoteProviderStatus) {
            guard let activeScope = snapshotScope,
                activeScope == settingsScope,
                providerSnapshot?.providers.contains(where: { $0.id == provider.id }) == true,
                let patch = field.patch(from: draft[field], provider: provider)
            else { return }
            Task { await applyPatch(patch, scope: activeScope) }
        }

        private func commitAPIKey(for provider: RemoteProviderStatus) {
            guard let activeScope = snapshotScope,
                activeScope == settingsScope,
                providerSnapshot?.providers.contains(where: { $0.id == provider.id }) == true
            else { return }
            let trimmed = draft.trimmed(.apiKey)
            guard !trimmed.isEmpty else { return }
            updateAPIKey(
                trimmed,
                for: provider,
                scope: activeScope,
                failureMessage: String(localized: "Could not save API key. Try again.")
            )
        }

        private func updateAPIKey(
            _ value: String,
            for provider: RemoteProviderStatus,
            scope: ProviderSettingsScope?,
            failureMessage: String
        ) {
            if value.isEmpty { isPreparingAuth = true }
            credentialSaveError = nil
            Task {
                defer { if value.isEmpty { isPreparingAuth = false } }
                if await applyPatch(RemoteProviderSettingsPatch(providerID: provider.id, apiKey: value), scope: scope) {
                    if draft.trimmed(.apiKey) == value { draft[.apiKey] = "" }
                    await ask.refreshProviders()
                } else {
                    credentialSaveError = scopeNotice ?? failureMessage
                }
            }
        }

        private func sendPatch(_ patch: RemoteProviderSettingsPatch) {
            Task { await applyPatch(patch) }
        }

        private func loadProviderSettings(
            scope: ProviderSettingsScope? = nil,
            revision: UInt64? = nil,
            forceRefresh: Bool
        ) async {
            let requestedScope = scope ?? settingsScope
            let requestRevision =
                revision
                ?? {
                    scopeRevision &+= 1
                    return scopeRevision
                }()
            isCheckingProviders = true
            let result = await ask.fetchProviderSettings(scope: requestedScope, forceRefresh: forceRefresh)
            guard settingsScope == requestedScope, scopeRevision == requestRevision else { return }
            isCheckingProviders = false
            snapshotScope = requestedScope
            providerSnapshot = result.snapshot
            scopeNotice = result.warning
            guard let providers = result.snapshot?.providers else { return }
            if let target = providers.first(where: { $0.id == selectedProviderID })
                ?? providers.first(where: \.isInstalled) ?? providers.first
            {
                selectProvider(target)
            }
        }

        @discardableResult
        private func applyPatch(_ patch: RemoteProviderSettingsPatch, scope: ProviderSettingsScope? = nil) async -> Bool
        {
            let requestedScope = scope ?? snapshotScope ?? settingsScope
            guard requestedScope == settingsScope else { return false }
            scopeRevision &+= 1
            let requestRevision = scopeRevision
            isCheckingProviders = true
            let outcome = await ask.applyProviderSettings(patch, scope: requestedScope)
            guard settingsScope == requestedScope, scopeRevision == requestRevision else { return false }
            isCheckingProviders = false
            guard let snapshot = outcome.primarySnapshot else {
                scopeNotice = outcome.warningMessage ?? String(localized: "Could not save provider settings.")
                return false
            }
            snapshotScope = requestedScope
            providerSnapshot = snapshot
            if let target = snapshot.providers.first(where: { $0.id == selectedProviderID }) ?? snapshot.providers.first
            {
                selectProvider(target)
            }
            scopeNotice = outcome.warningMessage
            return true
        }
    }
#endif
