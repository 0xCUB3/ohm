import AppKit
import OhmAgentRuntime
import OhmCore
import SwiftUI

// MARK: - Types

private enum ProviderField: Hashable {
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

private enum ProviderAuthState: String {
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
}

private struct ProviderDraft {
    // MARK: - Variables

    var values: [ProviderField: String] = [:]
    var authCode = ""
    var antigravityMethod = AntigravityAuthMethod.oauthPersonal.rawValue
    var codexSignInMethod = ProviderAuthController.CodexAuthMethod.chatgpt.rawValue
    var claudeSignInMethod = ProviderAuthController.ClaudeAuthMethod.claudeai.rawValue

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
        codexSignInMethod =
            provider.authMethod.flatMap(ProviderAuthController.CodexAuthMethod.init(rawValue:))?.rawValue
            ?? ProviderAuthController.CodexAuthMethod.chatgpt.rawValue
        claudeSignInMethod =
            provider.authMethod.flatMap(ProviderAuthController.ClaudeAuthMethod.init(rawValue:))?.rawValue
            ?? ProviderAuthController.ClaudeAuthMethod.claudeai.rawValue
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

/// The providers Ask can run, as Safari lays out its extensions: which are on at the left, and the chosen one's
/// account, model and command line at the right. With linked Macs, a pop-up picks whose settings these are.
struct OrbitProviderSettingsPane: View {
    // MARK: - Types

    private struct LoadKey: Equatable {
        let scope: ProviderSettingsScope
        let generation: UInt64
    }

    // MARK: - Static Variables

    private static let controlWidth: CGFloat = 260

    // MARK: - Variables

    let ask: AskSessionStore
    let deviceLink: DeviceLinkSessionStore?
    @Binding var focusedProviderID: String?

    @State private var settingsScope: ProviderSettingsScope = .thisMac
    @State private var loadGeneration: UInt64 = 0
    @State private var requestGeneration = 0
    @State private var pendingForceRefresh = false
    @State private var snapshotScope: ProviderSettingsScope?
    @State private var providerSnapshot: RemoteProviderSettingsSnapshot?
    @State private var selectedProviderID: String?
    @State private var isCheckingProviders = false
    @State private var scopeNotice: String?
    @State private var credentialSaveError: String?
    @State private var draft = ProviderDraft()
    @State private var authController = ProviderAuthController()
    @State private var isPreparingAuth = false
    @State private var pendingSignOutProvider: RemoteProviderStatus?
    @State private var pendingRemoveProvider: RemoteProviderStatus?
    @State private var showsCustomACPSheet = false
    @State private var customACPName = ""
    @State private var customACPBinary = ""
    @State private var customACPArgs = ""
    @FocusState private var focusedField: ProviderField?

    private var loadKey: LoadKey {
        LoadKey(scope: settingsScope, generation: loadGeneration)
    }

    private var showsScopeBar: Bool {
        deviceLink.map { ProviderSettingsScope.showsScopeBar(linkedMacCount: $0.pairedMacs.count) } ?? false
    }

    private var providers: [RemoteProviderStatus] {
        providerSnapshot?.providers ?? []
    }

    private var catalog: [RemoteProviderCatalogEntry] {
        providerSnapshot?.catalog ?? LocalProviderSettingsService.catalogEntries
    }

    private var selectedProvider: RemoteProviderStatus? {
        selectedProviderID.flatMap { id in providers.first(where: { $0.id == id }) }
    }

    // MARK: - Initializers

    init(
        ask: AskSessionStore,
        deviceLink: DeviceLinkSessionStore?,
        focusedProviderID: Binding<String?>
    ) {
        self.ask = ask
        self.deviceLink = deviceLink
        _focusedProviderID = focusedProviderID
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            if let deviceLink, showsScopeBar {
                Form { scopePopUp(deviceLink: deviceLink) }
                    .formStyle(.columns)
                    .fixedSize()
                    .padding(.top, OrbitSettingsMetrics.margin)
            }
            OrbitSettingsListDetail(height: 330) {
                providerList
            } detail: {
                if let selectedProvider {
                    providerDetail(selectedProvider)
                } else if isCheckingProviders {
                    OrbitSettingsProgressRow("Checking providers…")
                } else {
                    Text(scopeNotice ?? String(localized: "No local providers detected."))
                        .foregroundStyle(.secondary)
                }
            } footer: {
                listControls
            }
            .padding(.bottom, -OrbitSettingsMetrics.margin)
        }
        .task(id: loadKey) {
            await loadProviderSettings(for: loadKey)
        }
        .onDisappear { authController.cancel() }
        .onChange(of: focusedProviderID) { _, nextID in
            guard let nextID, let match = providers.first(where: { $0.id == nextID }) else { return }
            select(match)
            focusedProviderID = nil
        }
        .onChange(of: deviceLink?.pairedMacs.map(\.id) ?? []) { _, ids in
            if case .linkedMac(let id) = settingsScope, !ids.contains(id) {
                selectScope(.thisMac)
            } else if ids.isEmpty && settingsScope != .thisMac {
                selectScope(.thisMac)
            }
        }
        .onChange(of: focusedField) { previous, next in
            if let previous, previous != next, let selected = selectedProvider {
                commitFocusedField(previous, for: selected)
            }
        }
        .sheet(isPresented: $showsCustomACPSheet) { customACPProviderSheet }
        .confirmationDialog(
            "Sign out of \(pendingSignOutProvider?.title ?? "")?",
            isPresented: .isPresent($pendingSignOutProvider),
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
        .confirmationDialog(
            "Remove \(pendingRemoveProvider?.title ?? "")?",
            isPresented: .isPresent($pendingRemoveProvider),
            titleVisibility: .visible
        ) {
            if let provider = pendingRemoveProvider {
                Button("Remove", role: .destructive) {
                    pendingRemoveProvider = nil
                    if selectedProviderID == provider.id {
                        selectedProviderID = nil
                        draft.clear()
                    }
                    sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, removeProvider: true))
                }
            }
            Button("Cancel", role: .cancel) { pendingRemoveProvider = nil }
        } message: {
            if let provider = pendingRemoveProvider {
                Text("This removes \(provider.title) from your Ohm provider list.")
            }
        }
    }

    // MARK: - Actions - Scope

    private func scopePopUp(deviceLink: DeviceLinkSessionStore) -> some View {
        let validScope: ProviderSettingsScope = {
            if case .linkedMac(let id) = settingsScope,
                !deviceLink.pairedMacs.contains(where: { $0.id == id })
            {
                return .thisMac
            }
            return settingsScope
        }()
        return OrbitSettingsPopUp("Settings for", selection: Binding(get: { validScope }, set: { selectScope($0) })) {
            Text("This Mac").tag(ProviderSettingsScope.thisMac)
            ForEach(deviceLink.pairedMacs) { mac in
                Text(mac.isReachable ? mac.name : "\(mac.name) (Offline)").tag(ProviderSettingsScope.linkedMac(mac.id))
            }
            Divider()
            Text("All Macs").tag(ProviderSettingsScope.allMacs)
        }
    }

    private func selectScope(_ next: ProviderSettingsScope) {
        guard settingsScope != next else { return }
        settingsScope = next
        pendingForceRefresh = false
        loadGeneration &+= 1
        requestGeneration &+= 1
        snapshotScope = nil
        providerSnapshot = nil
        scopeNotice = nil
        focusedField = nil
        selectedProviderID = nil
        draft.clear()
        authController.cancel()
    }

    private func requestRefresh() {
        pendingForceRefresh = true
        loadGeneration &+= 1
        requestGeneration &+= 1
    }

    // MARK: - Actions - Providers

    private var providerList: some View {
        List(
            selection: Binding(
                get: { selectedProviderID },
                set: { id in
                    if let provider = providers.first(where: { $0.id == id }), id != selectedProviderID {
                        select(provider)
                    }
                })
        ) {
            ForEach(providers) { provider in
                let isOn = provider.isEnabled && provider.isInstalled
                HStack(spacing: 8) {
                    Toggle(
                        "Enable \(provider.title)",
                        isOn: Binding(
                            get: { isOn },
                            set: { sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, isEnabled: $0)) }
                        )
                    )
                    .labelsHidden()
                    .disabled(!provider.isInstalled && provider.customBinaryPath == nil)
                    OrbitProviderIcon(
                        providerID: provider.baseKindID, fallbackSymbol: provider.symbol, size: 20, muted: !isOn
                    )
                    .frame(width: 24)
                    Text(verbatim: provider.title).lineLimit(1)
                }
                .frame(height: 32)
                .listRowSeparator(.hidden)
            }
        }
    }

    @ViewBuilder
    private var listControls: some View {
        Menu("Add Provider", systemImage: "plus") { addProviderMenuItems }
            .orbitSettingsListButton()
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add Provider")
        Button("Remove Provider", systemImage: "minus") { pendingRemoveProvider = selectedProvider }
            .orbitSettingsListButton()
            .help("Remove Provider")
            .disabled(selectedProvider?.isRemovable != true)
        Button("Check Again", systemImage: "arrow.clockwise") { requestRefresh() }
            .orbitSettingsListButton()
            .help(checkedCaption)
            .disabled(isCheckingProviders)
        if isCheckingProviders, !providers.isEmpty { ProgressView().controlSize(.small) }
        if !providers.isEmpty { OrbitSettingsCaption(failure: scopeNotice) }
    }

    private func providerDetail(_ provider: RemoteProviderStatus) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OrbitSettingsMetrics.margin) {
                HStack(spacing: 12) {
                    OrbitProviderIcon(
                        providerID: provider.baseKindID, fallbackSymbol: provider.symbol, size: 32,
                        muted: !(provider.isEnabled && provider.isInstalled))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: [provider.title, provider.version].compactMap(\.self).joined(separator: " "))
                            .font(.headline)
                        HStack(spacing: 5) {
                            statusDot(for: provider, size: 6)
                            Text(verbatim: provider.compactStatusLine).foregroundStyle(.secondary)
                        }
                    }
                }
                Form { providerDetailRows(provider) }
                    .formStyle(.columns)
                    .fixedSize()
                    .frame(maxWidth: .infinity)
            }
            .padding(OrbitSettingsMetrics.margin)
        }
    }

    @ViewBuilder
    private func providerDetailRows(_ provider: RemoteProviderStatus) -> some View {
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

        if supportsInAppAuth {
            providerAuthRows(provider)
        }

        fieldRow(.displayName, title: "Display name", placeholder: provider.title, provider: provider)

        if !provider.models.isEmpty {
            OrbitSettingsPopUp(
                "Default model",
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
                ),
                width: Self.controlWidth
            ) {
                ForEach(provider.models) { model in Text(model.title).tag(model.id) }
            }
        }

        if let activeModel, activeModel.efforts.count > 1 {
            OrbitSettingsPopUp(
                "Effort",
                selection: Binding(
                    get: { provider.defaultEffortID ?? activeModel.defaultEffortID ?? "" },
                    set: {
                        sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, defaultEffortID: $0))
                    }
                ),
                width: Self.controlWidth
            ) {
                ForEach(activeModel.efforts) { effort in Text(effort.title).tag(effort.id) }
            }
        }

        if provider.baseKindID == "codex" || provider.baseKindID == "claude" {
            fieldRow(
                .homePath,
                title: "Config directory",
                placeholder: provider.baseKindID == "codex" ? "~/.codex" : "~/.claude",
                provider: provider,
                resetHelp: "Use default config directory",
                showsReset: !draft[.homePath].isEmpty || provider.homePath != nil,
                helpText: HarnessDiscovery.expandTildePath(draft[.homePath]) ?? "",
                onChoose: { choosePath(for: .homePath, directories: true, provider: provider) },
                onReset: { resetField(.homePath, for: provider) }
            )
        }

        fieldRow(
            .customPath,
            title: "CLI path",
            placeholder: provider.detectedBinaryPath ?? "Auto-detected from PATH",
            provider: provider,
            resetHelp: "Use auto-detected CLI path",
            showsReset: !draft[.customPath].isEmpty || provider.customBinaryPath != nil,
            helpText: HarnessDiscovery.expandTildePath(draft[.customPath]) ?? provider.detectedBinaryPath ?? "",
            onChoose: { choosePath(for: .customPath, directories: false, provider: provider) },
            onReset: { resetField(.customPath, for: provider) }
        )

        if provider.supportsCustomArguments {
            fieldRow(
                .customArgs,
                title: "Arguments",
                placeholder: provider.defaultArguments.isEmpty
                    ? "None" : provider.defaultArguments.joined(separator: " "),
                provider: provider
            )
        }

        if hasOverrides {
            Button("Reset Overrides") {
                sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, resetProvider: true))
            }
        }
    }

    private var addProviderMenuItems: some View {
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

    private var customACPProviderSheet: some View {
        OrbitSettingsForm {
            sheetField("Name", text: $customACPName, prompt: "My ACP Agent")
            sheetField("CLI path", text: $customACPBinary, prompt: "/usr/local/bin/my-agent")
            sheetField("Arguments", text: $customACPArgs, prompt: "acp")
            HStack {
                Button("Cancel", role: .cancel) { showsCustomACPSheet = false }
                Button("Add", action: addCustomACPProvider)
                    .keyboardShortcut(.defaultAction)
                    .disabled(customACPBinary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .orbitSettingsGroup()
        }
    }

    private func sheetField(_ title: LocalizedStringResource, text: Binding<String>, prompt: String) -> some View {
        OrbitSettingsRow(title) {
            TextField(text: text, prompt: Text(verbatim: prompt)) { Text(title) }
                .labelsHidden()
                .frame(width: Self.controlWidth)
        }
    }

    private func addCustomACPProvider() {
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

    private func addProvider(
        _ patch: RemoteProviderSettingsPatch, scope: ProviderSettingsScope?, fallbackID: String?
    ) {
        let requestedScope = scope ?? snapshotScope ?? settingsScope
        Task {
            let beforeIDs = Set(providers.map(\.id))
            await applyPatch(patch, scope: requestedScope)
            guard settingsScope == requestedScope else { return }
            let target =
                providers.first(where: { !beforeIDs.contains($0.id) })
                ?? fallbackID.flatMap { id in providers.first(where: { $0.id == id }) }
            if let target { select(target) }
        }
    }

    private func select(_ provider: RemoteProviderStatus) {
        if let previous = selectedProvider, previous.id != provider.id, let field = focusedField {
            commitFocusedField(field, for: previous)
            focusedField = nil
        }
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

    // MARK: - Actions - Auth

    @ViewBuilder
    private func providerAuthRows(_ provider: RemoteProviderStatus) -> some View {
        let isActiveHere = authController.activeProviderID == provider.id
        let isBusyHere = isActiveHere && authController.isBusy
        let isAnyAuthBusy = authController.isBusy || isPreparingAuth
        let authState = ProviderAuthState(provider.authStatus)
        let isSignedIn = authState == .authenticated
        let hasCredential = isSignedIn || authState == .configured
        let agyMethod = AntigravityAuthMethod(rawValue: draft.antigravityMethod) ?? .oauthPersonal

        authMethodPicker(for: provider, disabled: isAnyAuthBusy)

        if provider.baseKindID == "antigravity" && agyMethod.supportsAPIKey {
            OrbitSettingsRow("API key") {
                HStack(spacing: 8) {
                    if provider.hasAPIKey && draft[.apiKey].isEmpty {
                        Button("Clear") {
                            sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, apiKey: ""))
                        }
                        .disabled(isAnyAuthBusy)
                    }
                    SecureField(
                        "API key", text: draftBinding(.apiKey),
                        prompt: Text(provider.hasAPIKey ? "Saved" : "Enter API key")
                    )
                    .labelsHidden()
                    .frame(width: Self.controlWidth)
                    .focused($focusedField, equals: .apiKey)
                    .onSubmit { commitAPIKey(for: provider) }
                    if !draft.trimmed(.apiKey).isEmpty {
                        Button("Save") { commitAPIKey(for: provider) }
                            .disabled(isAnyAuthBusy)
                    }
                }
            }
        }

        if provider.baseKindID == "antigravity" && agyMethod.supportsGCP {
            fieldRow(.gcpProject, title: "GCP project", placeholder: "my-gcp-project", provider: provider)
            fieldRow(.gcpLocation, title: "GCP location", placeholder: "us-central1", provider: provider)
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if isBusyHere {
                    ProgressView().controlSize(.small)
                    if let status = authController.statusMessage {
                        Text(status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    if let url = authController.authorizationURL {
                        Button("Open browser") { authController.openAuthorizationURL() }
                        Button {
                            OrbitSettingsPlatform.copyToPasteboard(url.absoluteString)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("Copy sign-in link")
                    }
                    Button("Cancel") { authController.cancel() }
                } else {
                    let primaryTitle =
                        (provider.baseKindID == "antigravity" && !agyMethod.usesBrowser)
                        ? (hasCredential ? String(localized: "Reconnect") : String(localized: "Connect"))
                        : (isSignedIn ? String(localized: "Change account") : String(localized: "Sign in"))
                    Button(primaryTitle) { startSignIn(for: provider) }
                        .disabled(!provider.isInstalled || !provider.isEnabled || isAnyAuthBusy)
                    if hasCredential {
                        let isAgyKey =
                            provider.baseKindID == "antigravity" && agyMethod.supportsAPIKey && provider.hasAPIKey
                        Button(isAgyKey ? "Remove key" : "Sign out") { requestSignOut(for: provider) }
                            .disabled(isAnyAuthBusy)
                    }
                    Spacer(minLength: 0)
                }
            }

            if isBusyHere && authController.acceptsInput {
                HStack(spacing: 8) {
                    Group {
                        let placeholder =
                            authController.inputPrompt
                            ?? (authController.inputKind == .apiKey
                                ? String(localized: "API key") : String(localized: "Paste code"))
                        if authController.inputKind == .apiKey {
                            SecureField(placeholder, text: $draft.authCode, prompt: Text(placeholder))
                        } else {
                            TextField(placeholder, text: $draft.authCode, prompt: Text(placeholder))
                        }
                    }
                    .labelsHidden()
                    .frame(width: Self.controlWidth)
                    .onSubmit { authController.submitInput(draft.takeAuthCode()) }
                    Button("Connect") { authController.submitInput(draft.takeAuthCode()) }
                        .disabled(draft.authCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            authFeedback(isActiveHere: isActiveHere, isBusyHere: isBusyHere)
        }
    }

    @ViewBuilder
    private func authMethodPicker(for provider: RemoteProviderStatus, disabled: Bool) -> some View {
        switch provider.baseKindID {
        case "antigravity":
            authMethodPopUp($draft.antigravityMethod, for: provider, disabled: disabled) {
                ForEach(AntigravityAuthMethod.allCases) { Text($0.title).tag($0.rawValue) }
            }
        case "codex":
            authMethodPopUp($draft.codexSignInMethod, for: provider, disabled: disabled) {
                ForEach(ProviderAuthController.CodexAuthMethod.allCases, id: \.rawValue) {
                    Text($0.title).tag($0.rawValue)
                }
            }
        case "claude":
            authMethodPopUp($draft.claudeSignInMethod, for: provider, disabled: disabled) {
                ForEach(ProviderAuthController.ClaudeAuthMethod.allCases, id: \.rawValue) {
                    Text($0.title).tag($0.rawValue)
                }
            }
        default:
            EmptyView()
        }
    }

    private func authMethodPopUp(
        _ method: Binding<String>, for provider: RemoteProviderStatus, disabled: Bool,
        @ViewBuilder options: () -> some View
    ) -> some View {
        OrbitSettingsPopUp(
            "Account",
            selection: Binding(
                get: { method.wrappedValue },
                set: { next in
                    method.wrappedValue = next
                    sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, authMethod: next))
                }
            ),
            width: Self.controlWidth,
            options: options
        )
        .disabled(disabled)
    }

    @ViewBuilder
    private func authFeedback(isActiveHere: Bool, isBusyHere: Bool) -> some View {
        if let message = credentialSaveError ?? (isActiveHere ? authController.errorMessage : nil) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(OhmStatusTone.danger.color)
        } else if isActiveHere, !isBusyHere, authController.phase == .succeeded,
            let msg = authController.statusMessage
        {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(OhmStatusTone.success.color)
                Text(msg).font(.callout).foregroundStyle(.secondary)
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
            requestRefresh()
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
                requestRefresh()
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

    private func choosePath(for field: ProviderField, directories: Bool, provider: RemoteProviderStatus) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directories
        panel.canChooseDirectories = directories
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = String(localized: "Choose")
        if let current = HarnessDiscovery.expandTildePath(draft[field]) {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        draft[field] = url.path
        if let patch = field.patch(from: url.path, provider: provider) {
            sendPatch(patch)
        }
    }

    private func fieldRow(
        _ field: ProviderField,
        title: LocalizedStringResource,
        placeholder: String,
        provider: RemoteProviderStatus,
        resetHelp: LocalizedStringKey? = nil,
        showsReset: Bool = false,
        helpText: String = "",
        onChoose: (() -> Void)? = nil,
        onReset: (() -> Void)? = nil
    ) -> some View {
        OrbitSettingsRow(title) {
            HStack {
                TextField(text: draftBinding(field), prompt: Text(verbatim: placeholder)) { Text(title) }
                    .labelsHidden()
                    .frame(width: Self.controlWidth)
                    .focused($focusedField, equals: field)
                    .help(helpText)
                    .onSubmit { commitFocusedField(field, for: provider) }
                if let onChoose { Button("Choose…", action: onChoose) }
                if showsReset, let resetHelp, let onReset {
                    Button(resetHelp, systemImage: "arrow.uturn.backward", action: onReset)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help(resetHelp)
                }
            }
        }
    }

    private var checkedCaption: String {
        guard let checkedAt = providerSnapshot?.checkedAt else { return String(localized: "Recheck providers") }
        return String(
            localized: "Recheck providers. Last checked \(checkedAt.formatted(date: .omitted, time: .shortened)).")
    }

    // MARK: - Actions - Data

    private func isActiveProvider(_ provider: RemoteProviderStatus) -> Bool {
        snapshotScope == settingsScope && providers.contains(where: { $0.id == provider.id })
    }

    private func commitFocusedField(_ field: ProviderField, for provider: RemoteProviderStatus) {
        guard let activeScope = snapshotScope,
            isActiveProvider(provider),
            let patch = field.patch(from: draft[field], provider: provider)
        else { return }
        Task { await applyPatch(patch, scope: activeScope) }
    }

    private func commitAPIKey(for provider: RemoteProviderStatus) {
        guard let activeScope = snapshotScope, isActiveProvider(provider) else { return }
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

    private func nextRequestGeneration() -> Int {
        requestGeneration &+= 1
        return requestGeneration
    }

    private func sendPatch(_ patch: RemoteProviderSettingsPatch) {
        let generation = nextRequestGeneration()
        Task { await applyPatch(patch, generation: generation) }
    }

    private func applySnapshot(
        _ snapshot: RemoteProviderSettingsSnapshot?,
        scope: ProviderSettingsScope,
        notice: String?
    ) {
        snapshotScope = scope
        providerSnapshot = snapshot
        scopeNotice = notice
        guard let loaded = snapshot?.providers else { return }
        if let requestedID = focusedProviderID {
            focusedProviderID = nil
            if let requested = loaded.first(where: { $0.id == requestedID }) {
                select(requested)
            } else if let selectedID = selectedProviderID,
                let refreshed = loaded.first(where: { $0.id == selectedID })
            {
                draft.load(from: refreshed)
            }
        } else if let selectedID = selectedProviderID,
            let refreshed = loaded.first(where: { $0.id == selectedID })
        {
            draft.load(from: refreshed)
        } else if let first = loaded.first {
            select(first)
        }
    }

    private func loadProviderSettings(for key: LoadKey) async {
        let generation = nextRequestGeneration()
        let forceRefresh = pendingForceRefresh
        pendingForceRefresh = false
        isCheckingProviders = true
        defer {
            if generation == requestGeneration {
                isCheckingProviders = false
            }
        }
        if ask.providers.isEmpty { await ask.refreshProviders() }
        guard !Task.isCancelled, key == loadKey, generation == requestGeneration else { return }
        let result = await ask.fetchProviderSettings(scope: key.scope, forceRefresh: forceRefresh)
        guard !Task.isCancelled, key == loadKey, generation == requestGeneration else { return }
        applySnapshot(result.snapshot, scope: key.scope, notice: result.warning)
    }

    @discardableResult
    private func applyPatch(
        _ patch: RemoteProviderSettingsPatch,
        scope: ProviderSettingsScope? = nil,
        generation: Int? = nil
    ) async -> Bool {
        let requestedScope = scope ?? snapshotScope ?? settingsScope
        guard requestedScope == settingsScope else { return false }
        let expectedGeneration = generation ?? nextRequestGeneration()
        guard expectedGeneration == requestGeneration else { return false }
        isCheckingProviders = true
        defer {
            if settingsScope == requestedScope, expectedGeneration == requestGeneration {
                isCheckingProviders = false
            }
        }
        let outcome = await ask.applyProviderSettings(patch, scope: requestedScope)
        guard settingsScope == requestedScope, expectedGeneration == requestGeneration else { return false }
        guard let snapshot = outcome.primarySnapshot else {
            scopeNotice = outcome.warningMessage ?? String(localized: "Could not save provider settings.")
            return false
        }
        applySnapshot(snapshot, scope: requestedScope, notice: outcome.warningMessage)
        return true
    }
}
