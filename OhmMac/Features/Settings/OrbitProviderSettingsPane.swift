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
        var patch = RemoteProviderSettingsPatch(providerID: provider.id)
        func set(_ current: String?, _ target: WritableKeyPath<RemoteProviderSettingsPatch, String?>) -> Bool {
            guard trimmed != (current ?? "") else { return false }
            patch[keyPath: target] = trimmed
            return true
        }
        switch self {
        case .displayName:
            guard trimmed != (provider.displayNameOverride ?? provider.title) else { return nil }
            patch.displayNameOverride = (trimmed.isEmpty || trimmed == provider.title) ? "" : trimmed
        case .customPath: guard set(provider.customBinaryPath, \.customBinaryPath) else { return nil }
        case .customArgs:
            let parsed = ProviderDraft.parseArguments(raw)
            guard parsed != (provider.customArguments ?? []) else { return nil }
            patch.customArguments = parsed
        case .homePath: guard set(provider.homePath, \.homePath) else { return nil }
        case .gcpProject: guard set(provider.gcpProject, \.gcpProject) else { return nil }
        case .gcpLocation: guard set(provider.gcpLocation, \.gcpLocation) else { return nil }
        case .apiKey: return nil
        }
        return patch
    }
}

extension RemoteProviderStatus {
    static let inAppAuthKinds: Set<String> = ["antigravity", "codex", "claude"]

    var supportsInAppAuth: Bool { Self.inAppAuthKinds.contains(baseKindID) }

    var executablePath: String? {
        HarnessDiscovery.expandTildePath(customBinaryPath) ?? detectedBinaryPath
    }

    var defaultAuthMethod: String {
        switch baseKindID {
        case "antigravity": authMethod ?? AntigravityAuthMethod.oauthPersonal.rawValue
        case "codex":
            authMethod.flatMap(ProviderAuthController.CodexAuthMethod.init(rawValue:))?.rawValue
                ?? ProviderAuthController.CodexAuthMethod.chatgpt.rawValue
        case "claude":
            authMethod.flatMap(ProviderAuthController.ClaudeAuthMethod.init(rawValue:))?.rawValue
                ?? ProviderAuthController.ClaudeAuthMethod.claudeai.rawValue
        default: ""
        }
    }

    var dotColor: Color {
        if isInstalled, !isEnabled { return .secondary.opacity(0.55) }
        return switch state {
        case .authenticated: OhmStatusTone.success.color
        case .configured, .unauthenticated: OhmStatusTone.warning.color
        case .unavailable, .broken: OhmStatusTone.danger.color.opacity(0.85)
        case .unknown, .timedOut: .secondary.opacity(0.65)
        }
    }
}

/// Shared inline input and feedback views for interactive provider sign-in.
struct OrbitProviderAuthInputRow: View {
    let authController: ProviderAuthController
    @Binding var text: String
    var width: CGFloat? = nil
    var prominentTextColor: Color? = nil
    let onSubmit: () -> Void

    var body: some View {
        let placeholder =
            authController.inputPrompt
            ?? String(localized: authController.inputKind == .apiKey ? "API key" : "Paste code")
        HStack(spacing: prominentTextColor == nil ? 8 : 6) {
            Group {
                if authController.inputKind == .apiKey {
                    SecureField(placeholder, text: $text, prompt: Text(verbatim: placeholder))
                } else {
                    TextField(placeholder, text: $text, prompt: Text(verbatim: placeholder))
                }
            }
            .modifier(AuthInputStyle(width: width))
            .onSubmit(onSubmit)
            Button(action: onSubmit) {
                if let prominentTextColor {
                    Text("Connect").foregroundStyle(prominentTextColor)
                } else {
                    Text("Connect")
                }
            }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private struct AuthInputStyle: ViewModifier {
        let width: CGFloat?
        func body(content: Content) -> some View {
            if let width {
                content.labelsHidden().frame(width: width)
            } else {
                content.textFieldStyle(.roundedBorder)
            }
        }
    }
}

/// Shared error or success status line shown after a provider sign-in attempt.
struct OrbitProviderAuthFeedbackRow: View {
    let errorMessage: String?
    let isSucceeded: Bool
    let statusMessage: String?
    var font: Font = .callout

    var body: some View {
        if let errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                .font(font)
                .foregroundStyle(OhmStatusTone.danger.color)
        } else if isSucceeded, let statusMessage {
            Label(statusMessage, systemImage: "checkmark.circle.fill")
                .font(font)
                .foregroundStyle(OhmStatusTone.success.color)
        }
    }
}

private struct ProviderDraft {
    // MARK: - Static Variables

    static let homePathKinds: Set<String> = ["codex", "claude"]

    // MARK: - Variables

    var values: [ProviderField: String] = [:]
    var authCode = ""
    var authMethod = ""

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
        authMethod = provider.defaultAuthMethod
    }

    mutating func clear() {
        values.removeAll()
        (authCode, authMethod) = ("", "")
    }

    mutating func takeAuthCode() -> String {
        defer { authCode = "" }
        return authCode
    }

    // MARK: - Actions - Queries

    func trimmed(_ field: ProviderField) -> String { self[field].trimmingCharacters(in: .whitespacesAndNewlines) }
    static func parseArguments(_ raw: String) -> [String] { raw.split(whereSeparator: \.isWhitespace).map(String.init) }
}

// MARK: - OrbitProviderSettingsPane

/// Ask's settings, as Safari lays out its websites: General and the providers, with which are on, at the left, and
/// what the chosen one holds at the right. They are the settings of the Mac, or Macs, in `settingsScope`, which is
/// also its identity, so nothing of one Mac's shows or saves under another.
struct OrbitProviderSettingsPane<General: View>: View {
    // MARK: - Types

    /// What the person is asked before it happens.
    private enum Question {
        case signOut(RemoteProviderStatus)
        case remove(RemoteProviderStatus)

        var dialogTitle: Text {
            if case .signOut(let p) = self { return Text("Sign out of \(p.title)?") }
            if case .remove(let p) = self { return Text("Remove \(p.title)?") }
            return Text(verbatim: "")
        }
        var actionTitle: LocalizedStringKey { if case .signOut = self { "Sign out" } else { "Remove" } }
        var message: Text {
            switch self {
            case .signOut(let p):
                Text(
                    "Sign out of \(p.title)? This signs out of \(p.title) everywhere on this Mac unless a separate settings folder is set."
                )
            case .remove(let p): Text("This removes \(p.title) from your Ohm provider list.")
            }
        }
    }

    // MARK: - Variables

    let ask: AskSessionStore
    let settingsScope: ProviderSettingsScope
    @Binding var focusedProviderID: String?
    /// The rows that belong to no one provider.
    @ViewBuilder let general: General

    @State private var recheckCount = 0
    @State private var requestGeneration = 0
    @State private var providerSnapshot: RemoteProviderSettingsSnapshot?
    @State private var selectedProviderID: String?
    @State private var isCheckingProviders = false
    @State private var scopeNotice: String?
    @State private var credentialSaveError: String?
    @State private var draft = ProviderDraft()
    @State private var authController = ProviderAuthController()
    @State private var isPreparingAuth = false
    @State private var question: Question?
    @State private var addsCustomProvider = false
    @State private var showsDetails = false
    @FocusState private var focusedField: ProviderField?

    private var isThisMac: Bool { settingsScope == .thisMac }
    private var isAuthBusy: Bool { authController.isBusy || isPreparingAuth }
    private var providers: [RemoteProviderStatus] { providerSnapshot?.providers ?? [] }
    private var selectedProvider: RemoteProviderStatus? { providers.first { $0.id == selectedProviderID } }

    // MARK: - Body

    var body: some View {
        OrbitSettingsListDetail {
            providerList
        } detail: {
            ScrollView {
                if let selectedProvider { providerDetail(selectedProvider) } else { OrbitSettingsForm { general } }
            }
            .scrollBounceBehavior(.basedOnSize)
        } footer: {
            listControls
        }
        .task(id: recheckCount) { await loadProviderSettings() }
        .onDisappear {
            authController.cancel()
            requestGeneration &+= 1
        }
        .onChange(of: focusedProviderID) { _, nextID in
            guard let nextID, let match = providers.first(where: { $0.id == nextID }) else { return }
            select(match)
            focusedProviderID = nil
        }
        .onChange(of: focusedField) { previous, next in
            if let previous, previous != next, let selected = selectedProvider {
                commitFocusedField(previous, for: selected)
            }
        }
        .sheet(isPresented: $showsDetails) { if let selectedProvider { detailsSheet(selectedProvider) } }
        .sheet(isPresented: $addsCustomProvider) { CustomProviderSheet { addProvider($0) } }
        .confirmationDialog(
            question?.dialogTitle ?? Text(verbatim: ""), isPresented: .isPresent($question), titleVisibility: .visible
        ) {
            if let question {
                Button(question.actionTitle, role: .destructive) {
                    if case .signOut(let p) = question { performSignOut(for: p) }
                    if case .remove(let p) = question { remove(p) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let question { question.message }
        }
    }

    // MARK: - Actions

    private func requestRefresh() {
        recheckCount += 1
        requestGeneration &+= 1
    }

    // MARK: - Actions - Providers

    private var providerList: some View {
        List(
            selection: Binding(
                get: { selectedProvider?.id ?? "" },
                set: { id in if id != selectedProviderID { select(providers.first { $0.id == id }) } })
        ) {
            Label("General", systemImage: "gearshape")
                .listItemTint(.monochrome).frame(height: 32).listRowSeparator(.hidden).tag("")
            Section("Providers") {
                ForEach(providers) { row($0) }
                if providers.isEmpty, !isCheckingProviders {
                    Text("No Providers").foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
            }
        }
    }

    private func row(_ provider: RemoteProviderStatus) -> some View {
        let isOn = provider.isEnabled && provider.isInstalled
        return HStack(spacing: 8) {
            Toggle(
                "Enable \(provider.title)",
                isOn: Binding(
                    get: { isOn },
                    set: { sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, isEnabled: $0)) })
            )
            .labelsHidden().disabled(!provider.isInstalled && provider.customBinaryPath == nil)
            OrbitProviderIcon(providerID: provider.baseKindID, fallbackSymbol: provider.symbol, size: 20, muted: !isOn)
                .frame(width: 24)
            Text(verbatim: provider.title).lineLimit(1)
        }
        .frame(height: 32).listRowSeparator(.hidden)
    }

    @ViewBuilder
    private var listControls: some View {
        Menu("Add Provider", systemImage: "plus") {
            Group {
                ForEach(providerSnapshot?.catalog ?? LocalProviderSettingsService.catalogEntries) { entry in
                    Button {
                        addProvider(RemoteProviderSettingsPatch(addProviderKindID: entry.id), fallbackID: entry.id)
                    } label: {
                        Label(entry.title, systemImage: entry.symbol)
                    }
                }
                Divider()
                Button("Custom Agent…", systemImage: "terminal") { addsCustomProvider = true }
            }
            .labelStyle(.titleAndIcon)
        }
        .orbitSettingsListButton().menuIndicator(.hidden).fixedSize().help("Add Provider").disabled(!isThisMac)
        Button("Remove Provider", systemImage: "minus") { question = selectedProvider.map(Question.remove) }
            .orbitSettingsListButton().help("Remove Provider")
            .disabled(!isThisMac || selectedProvider?.isRemovable != true)
        Button("Check Again", systemImage: "arrow.clockwise") { requestRefresh() }
            .orbitSettingsListButton().disabled(isCheckingProviders)
            .help(
                providerSnapshot.map {
                    String(
                        localized:
                            "Recheck providers. Last checked \($0.checkedAt.formatted(date: .omitted, time: .shortened))."
                    )
                } ?? String(localized: "Recheck providers"))
        if isCheckingProviders { ProgressView().controlSize(.small) }
        OrbitSettingsCaption(failure: scopeNotice)
    }

    private func providerDetail(_ provider: RemoteProviderStatus) -> some View {
        VStack(alignment: .leading, spacing: OrbitSettingsMetrics.margin) {
            HStack(spacing: 12) {
                OrbitProviderIcon(
                    providerID: provider.baseKindID, fallbackSymbol: provider.symbol, size: 48,
                    muted: !(provider.isEnabled && provider.isInstalled))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: [provider.title, provider.version].compactMap(\.self).joined(separator: " "))
                        .font(.headline)
                    HStack(spacing: 5) {
                        Circle().fill(provider.dotColor).frame(width: 6, height: 6)
                        Text(verbatim: provider.compactStatusLine).foregroundStyle(.secondary)
                    }
                }
            }
            OrbitSettingsForm(margin: 0) { providerDetailRows(provider) }
        }
        .padding(OrbitSettingsMetrics.margin)
    }

    @ViewBuilder
    private func providerDetailRows(_ provider: RemoteProviderStatus) -> some View {
        let activeModel =
            provider.models.first { $0.id == provider.defaultModelID }
            ?? provider.models.first(where: \.isDefault) ?? provider.models.first
        let remoteTargetName: String? =
            switch settingsScope {
            case .thisMac: nil
            case .linkedMac(let id):
                ask.deviceLink.pairedMacs.first(where: { $0.id == id })?.name
                    ?? String(localized: "that Mac")
            case .allMacs: String(localized: "each Mac")
            }
        if provider.state == .unavailable,
            let descriptor = HarnessProviderDescriptor.descriptor(forIDOrBinary: provider.baseKindID)
        {
            let hint =
                if let remoteTargetName {
                    String(localized: "On \(remoteTargetName): \(descriptor.installHint)")
                } else {
                    descriptor.installHint
                }
            Text(verbatim: hint).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if isThisMac && provider.supportsInAppAuth {
            providerAuthRows(provider)
        } else if provider.state == .unauthenticated, let command = provider.signInHint {
            if let remoteTargetName {
                Text("On \(remoteTargetName), run “\(command)” in Terminal to sign in.").foregroundStyle(.secondary)
            } else {
                Text("To sign in, run “\(command)” in Terminal.").foregroundStyle(.secondary)
            }
        }
        if !provider.models.isEmpty {
            popUp(
                "Default model",
                selection: Binding(
                    get: { activeModel?.id ?? "" },
                    set: { nextID in
                        let hostID: UUID? = if case .linkedMac(let mac) = settingsScope { mac } else { nil }
                        sendPatch(
                            RemoteProviderSettingsPatch(
                                providerID: provider.id, defaultModelID: nextID,
                                defaultEffortID: ask.effort(
                                    forModelID: nextID, of: provider.id, on: hostID,
                                    setting: provider.models.first { $0.id == nextID }?.defaultEffortID)))
                    })
            ) { ForEach(provider.models) { Text($0.title).tag($0.id) } }.orbitSettingsGroup()
        }
        if let activeModel, activeModel.efforts.count > 1 {
            popUp(
                "Effort",
                selection: Binding(
                    get: { provider.defaultEffortID ?? activeModel.defaultEffortID ?? "" },
                    set: { sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, defaultEffortID: $0)) })
            ) { ForEach(activeModel.efforts) { Text($0.title).tag($0.id) } }
        }
        Button("Details…") { showsDetails = true }.orbitSettingsGroup()
    }

    private func popUp<Content: View>(
        _ title: LocalizedStringResource, selection: Binding<String>, @ViewBuilder content: () -> Content
    ) -> some View {
        OrbitSettingsPopUp(title, selection: selection, width: OrbitSettingsMetrics.fieldWidth, options: content)
    }

    /// The provider's name in Ohm, and what few people change.
    private func detailsSheet(_ provider: RemoteProviderStatus) -> some View {
        let hasOverrides =
            [provider.displayNameOverride, provider.defaultModelID, provider.defaultEffortID].contains { $0 != nil }
            || [provider.customBinaryPath, provider.homePath, provider.gcpProject, provider.gcpLocation]
                .contains { $0?.isEmpty == false }
            || provider.customArguments?.isEmpty == false
            || (provider.authMethod?.isEmpty == false && provider.baseKindID != "antigravity")
            || provider.hasAPIKey
        return OrbitSettingsSheet("Details", height: nil) {
            OrbitSettingsForm(margin: 0) {
                fieldRow(.displayName, title: "Display name", placeholder: provider.title, provider: provider)
                if isThisMac { localRows(provider) }
            }
        } actions: {
            if isThisMac {
                Button("Reset Overrides") {
                    sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, resetProvider: true))
                }
                .disabled(!hasOverrides)
            }
        }
        .onDisappear {
            guard let selectedProvider else { return }
            for field in draft.values.keys { commitFocusedField(field, for: selectedProvider) }
        }
    }

    /// Where the provider's command line and account live, which no other Mac shares.
    @ViewBuilder
    private func localRows(_ provider: RemoteProviderStatus) -> some View {
        if provider.baseKindID == "apple-intelligence" {
            OrbitSettingsRow("Model") {
                Text("Built-in on-device model")
                    .foregroundStyle(.secondary)
            }
        } else {
            if ProviderDraft.homePathKinds.contains(provider.baseKindID) {
                fieldRow(
                    .homePath, title: "Settings folder",
                    placeholder: provider.baseKindID == "codex" ? "~/.codex" : "~/.claude", provider: provider,
                    resetHelp: "Use default folder",
                    showsReset: !draft[.homePath].isEmpty || provider.homePath != nil,
                    helpText: HarnessDiscovery.expandTildePath(draft[.homePath]) ?? "", directories: true)
            }
            fieldRow(
                .customPath, title: "Program path", placeholder: provider.detectedBinaryPath ?? "Found automatically",
                provider: provider, resetHelp: "Find automatically",
                showsReset: !draft[.customPath].isEmpty || provider.customBinaryPath != nil,
                helpText: HarnessDiscovery.expandTildePath(draft[.customPath]) ?? provider.detectedBinaryPath ?? "",
                directories: false)
            if provider.supportsCustomArguments {
                fieldRow(
                    .customArgs, title: "Arguments",
                    placeholder: provider.defaultArguments.isEmpty
                        ? "None" : provider.defaultArguments.joined(separator: " "),
                    provider: provider)
            }
        }
    }

    private func addProvider(_ patch: RemoteProviderSettingsPatch, fallbackID: String? = nil) {
        Task {
            let beforeIDs = Set(providers.map(\.id))
            await applyPatch(patch)
            let target =
                providers.first { !beforeIDs.contains($0.id) }
                ?? fallbackID.flatMap { id in providers.first { $0.id == id } }
            if let target { select(target) }
        }
    }

    private func remove(_ provider: RemoteProviderStatus) {
        if selectedProviderID == provider.id {
            selectedProviderID = nil
            draft.clear()
        }
        sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, removeProvider: true))
    }

    /// Shows `provider`, or the general settings without one.
    private func select(_ provider: RemoteProviderStatus?) {
        if let previous = selectedProvider, previous.id != provider?.id, let field = focusedField {
            commitFocusedField(field, for: previous)
            focusedField = nil
        }
        (selectedProviderID, credentialSaveError) = (provider?.id, nil)
        guard let provider else { return }
        draft.load(from: provider)
        authController.resetIfIdle(for: provider.id)
    }

    // MARK: - Actions - Auth

    @ViewBuilder
    private func providerAuthRows(_ provider: RemoteProviderStatus) -> some View {
        let isAntigravity = provider.baseKindID == "antigravity"
        let isActiveHere = authController.activeProviderID == provider.id
        let (isBusyHere, isSignedIn) = (isActiveHere && authController.isBusy, provider.state == .authenticated)
        let hasCredential = isSignedIn || provider.state == .configured
        let agyMethod = AntigravityAuthMethod(rawValue: draft.authMethod) ?? .oauthPersonal

        authMethodPicker(for: provider, disabled: isAuthBusy)
        if isAntigravity && agyMethod.supportsAPIKey {
            OrbitSettingsRow("API key") {
                HStack(spacing: 8) {
                    if provider.hasAPIKey && draft[.apiKey].isEmpty {
                        Button("Clear") { sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, apiKey: "")) }
                            .disabled(isAuthBusy)
                    }
                    SecureField(
                        "API key", text: draftBinding(.apiKey),
                        prompt: Text(provider.hasAPIKey ? "Saved" : "Enter API key")
                    )
                    .labelsHidden().frame(width: OrbitSettingsMetrics.fieldWidth)
                    .focused($focusedField, equals: .apiKey).onSubmit { commitAPIKey(for: provider) }
                    if !draft.trimmed(.apiKey).isEmpty {
                        Button("Save") { commitAPIKey(for: provider) }.disabled(isAuthBusy)
                    }
                }
            }
        }
        if isAntigravity && agyMethod.supportsGCP {
            fieldRow(.gcpProject, title: "Google Cloud project", placeholder: "my-project", provider: provider)
            fieldRow(.gcpLocation, title: "Google Cloud region", placeholder: "us-central1", provider: provider)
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
                        (isAntigravity && !agyMethod.usesBrowser)
                        ? String(localized: hasCredential ? "Reconnect" : "Connect")
                        : String(localized: isSignedIn ? "Change account" : "Sign in")
                    Button(primaryTitle) { startSignIn(for: provider) }
                        .disabled(!provider.isInstalled || !provider.isEnabled || isAuthBusy)
                    if hasCredential {
                        let isAgyKey = isAntigravity && agyMethod.supportsAPIKey && provider.hasAPIKey
                        Button(isAgyKey ? "Remove key" : "Sign out") { requestSignOut(for: provider) }
                            .disabled(isAuthBusy)
                    }
                    Spacer(minLength: 0)
                }
            }
            if isBusyHere && authController.acceptsInput {
                OrbitProviderAuthInputRow(
                    authController: authController, text: $draft.authCode, width: OrbitSettingsMetrics.fieldWidth
                ) {
                    authController.submitInput(draft.takeAuthCode())
                }
            }
            OrbitProviderAuthFeedbackRow(
                errorMessage: credentialSaveError ?? (isActiveHere ? authController.errorMessage : nil),
                isSucceeded: isActiveHere && !isBusyHere && authController.phase == .succeeded,
                statusMessage: authController.statusMessage)
        }
    }

    private func authMethodPicker(for provider: RemoteProviderStatus, disabled: Bool) -> some View {
        popUp(
            "Account",
            selection: Binding(
                get: { draft.authMethod },
                set: { next in
                    draft.authMethod = next
                    sendPatch(RemoteProviderSettingsPatch(providerID: provider.id, authMethod: next))
                })
        ) {
            switch provider.baseKindID {
            case "antigravity": ForEach(AntigravityAuthMethod.allCases) { Text($0.title).tag($0.rawValue) }
            case "codex":
                ForEach(ProviderAuthController.CodexAuthMethod.allCases, id: \.rawValue) {
                    Text($0.title).tag($0.rawValue)
                }
            default:
                ForEach(ProviderAuthController.ClaudeAuthMethod.allCases, id: \.rawValue) {
                    Text($0.title).tag($0.rawValue)
                }
            }
        }
        .disabled(disabled)
    }

    private func requestSignOut(for provider: RemoteProviderStatus) {
        guard !isAuthBusy else { return }
        let isSharedCLI =
            ProviderDraft.homePathKinds.contains(provider.baseKindID)
            && HarnessDiscovery.expandTildePath(provider.homePath) == nil
        if isSharedCLI { question = .signOut(provider) } else { performSignOut(for: provider) }
    }

    private func refreshAfterAuth() async {
        requestRefresh()
        await ask.refreshProviders()
    }

    private func performSignOut(for provider: RemoteProviderStatus) {
        guard !isAuthBusy else { return }
        let method = draft.authMethod
        if provider.baseKindID == "antigravity", AntigravityAuthMethod(rawValue: method)?.supportsAPIKey == true {
            return updateAPIKey("", for: provider, failureMessage: String(localized: "Couldn’t sign out. Try again."))
        }
        authController.signOut(
            providerID: provider.id, baseKindID: provider.baseKindID, executablePath: provider.executablePath,
            method: method, homePath: HarnessDiscovery.expandTildePath(provider.homePath), onComplete: refreshAfterAuth)
    }

    private func startSignIn(for provider: RemoteProviderStatus) {
        guard !isAuthBusy, let executablePath = provider.executablePath else { return }
        (isPreparingAuth, draft.authCode, credentialSaveError) = (true, "", nil)
        let (method, pendingAPIKey, pendingProject, pendingLocation) = (
            draft.authMethod, draft.trimmed(.apiKey), draft.trimmed(.gcpProject), draft.trimmed(.gcpLocation)
        )
        let isAntigravity = provider.baseKindID == "antigravity"
        Task {
            defer { isPreparingAuth = false }
            if isAntigravity {
                var patch = RemoteProviderSettingsPatch(providerID: provider.id, authMethod: method)
                if !pendingAPIKey.isEmpty { patch.apiKey = pendingAPIKey }
                if !pendingProject.isEmpty { patch.gcpProject = pendingProject }
                if !pendingLocation.isEmpty { patch.gcpLocation = pendingLocation }
                guard await applyPatch(patch) else {
                    credentialSaveError = scopeNotice ?? String(localized: "Couldn’t save the key. Try again.")
                    return
                }
                if !pendingAPIKey.isEmpty { draft[.apiKey] = "" }
            }
            authController.startSignIn(
                ProviderAuthController.SignInRequest(
                    providerID: provider.id, baseKindID: provider.baseKindID, executablePath: executablePath,
                    method: method, homePath: HarnessDiscovery.expandTildePath(provider.homePath),
                    gcpProject: pendingProject.isEmpty ? provider.gcpProject : pendingProject,
                    gcpLocation: pendingLocation.isEmpty ? provider.gcpLocation : pendingLocation,
                    apiKey: pendingAPIKey.isEmpty ? nil : pendingAPIKey,
                    hasSavedAPIKey: isAntigravity && provider.hasAPIKey),
                onComplete: refreshAfterAuth)
        }
    }

    // MARK: - Actions - Field Helpers

    private func draftBinding(_ field: ProviderField) -> Binding<String> {
        Binding(get: { draft[field] }, set: { draft[field] = $0 })
    }

    private func setField(_ field: ProviderField, to value: String, for provider: RemoteProviderStatus) {
        draft[field] = value
        if let patch = field.patch(from: value, provider: provider) { sendPatch(patch) }
    }

    private func choosePath(for field: ProviderField, directories: Bool, provider: RemoteProviderStatus) {
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories) = (!directories, directories)
        (panel.allowsMultipleSelection, panel.showsHiddenFiles) = (false, true)
        panel.prompt = String(localized: "Choose")
        if let current = HarnessDiscovery.expandTildePath(draft[field]) {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setField(field, to: url.path, for: provider)
    }

    private func fieldRow(
        _ field: ProviderField, title: LocalizedStringResource, placeholder: String, provider: RemoteProviderStatus,
        resetHelp: LocalizedStringKey? = nil, showsReset: Bool = false, helpText: String = "", directories: Bool? = nil
    ) -> some View {
        OrbitSettingsRow(title) {
            HStack {
                TextField(text: draftBinding(field), prompt: Text(verbatim: placeholder)) { Text(title) }
                    .labelsHidden().frame(width: OrbitSettingsMetrics.fieldWidth)
                    .focused($focusedField, equals: field).help(helpText)
                    .onSubmit { commitFocusedField(field, for: provider) }
                if let directories {
                    Button("Choose…") { choosePath(for: field, directories: directories, provider: provider) }
                }
                if showsReset, let resetHelp {
                    Button(resetHelp, systemImage: "arrow.uturn.backward") { setField(field, to: "", for: provider) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help(resetHelp)
                }
            }
        }
    }

    // MARK: - Actions - Data

    private func isActiveProvider(_ provider: RemoteProviderStatus) -> Bool {
        providers.contains { $0.id == provider.id }
    }

    private func commitFocusedField(_ field: ProviderField, for provider: RemoteProviderStatus) {
        guard isActiveProvider(provider), let patch = field.patch(from: draft[field], provider: provider) else {
            return
        }
        Task { await applyPatch(patch) }
    }

    private func commitAPIKey(for provider: RemoteProviderStatus) {
        let trimmed = draft.trimmed(.apiKey)
        if isActiveProvider(provider), !trimmed.isEmpty {
            updateAPIKey(
                trimmed, for: provider, failureMessage: String(localized: "Could not save API key. Try again."))
        }
    }

    private func updateAPIKey(_ value: String, for provider: RemoteProviderStatus, failureMessage: String) {
        if value.isEmpty { isPreparingAuth = true }
        credentialSaveError = nil
        Task {
            defer { if value.isEmpty { isPreparingAuth = false } }
            if await applyPatch(RemoteProviderSettingsPatch(providerID: provider.id, apiKey: value)) {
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

    private func applySnapshot(_ snapshot: RemoteProviderSettingsSnapshot?, notice: String?) {
        (providerSnapshot, scopeNotice) = (snapshot, notice)
        guard let loaded = snapshot?.providers else { return }
        if let requestedID = focusedProviderID {
            focusedProviderID = nil
            if let requested = loaded.first(where: { $0.id == requestedID }) { return select(requested) }
        }
        if let refreshed = loaded.first(where: { $0.id == selectedProviderID }) { draft.load(from: refreshed) }
    }

    private func withChecking<T>(generation: Int, _ body: () async -> T) async -> T {
        isCheckingProviders = true
        defer { if generation == requestGeneration { isCheckingProviders = false } }
        return await body()
    }

    private func loadProviderSettings() async {
        let generation = nextRequestGeneration()
        await withChecking(generation: generation) {
            if case .linkedMac(let id) = settingsScope, let known = ask.settingsSnapshot(for: id) {
                applySnapshot(known, notice: nil)
            }
            if ask.providers.isEmpty { await ask.refreshProviders() }
            guard !Task.isCancelled, generation == requestGeneration else { return }
            let result = await ask.fetchProviderSettings(scope: settingsScope, forceRefresh: recheckCount > 0)
            guard !Task.isCancelled, generation == requestGeneration else { return }
            applySnapshot(result.snapshot, notice: result.warning)
        }
    }

    @discardableResult
    private func applyPatch(_ patch: RemoteProviderSettingsPatch, generation: Int? = nil) async -> Bool {
        let expectedGeneration = generation ?? nextRequestGeneration()
        guard expectedGeneration == requestGeneration else { return false }
        return await withChecking(generation: expectedGeneration) {
            let outcome = await ask.applyProviderSettings(patch, scope: settingsScope)
            guard expectedGeneration == requestGeneration else { return false }
            guard let snapshot = outcome.primarySnapshot else {
                scopeNotice = outcome.warningMessage ?? String(localized: "Could not save provider settings.")
                return false
            }
            applySnapshot(snapshot, notice: outcome.warningMessage)
            return true
        }
    }
}

// MARK: - CustomProviderSheet

/// Asks for the agent a person adds by hand.
private struct CustomProviderSheet: View {
    let add: (RemoteProviderSettingsPatch) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var binary = ""
    @State private var arguments = ""

    private var path: String { binary.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        OrbitSettingsFormSheet(title: "Add", isReady: !path.isEmpty, action: submit) {
            field("Name", text: $name, prompt: "My Agent")
            field("Program path", text: $binary, prompt: "/usr/local/bin/my-agent")
            field("Arguments", text: $arguments, prompt: "serve")
        }
    }

    private func field(_ title: LocalizedStringResource, text: Binding<String>, prompt: String) -> some View {
        OrbitSettingsRow(title) {
            TextField(text: text, prompt: Text(verbatim: prompt)) { Text(title) }
                .labelsHidden().frame(width: OrbitSettingsMetrics.fieldWidth)
        }
    }

    private func submit() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
        add(
            RemoteProviderSettingsPatch(
                isEnabled: true, displayNameOverride: name.isEmpty ? nil : name, customBinaryPath: path,
                customArguments: ProviderDraft.parseArguments(arguments), addProviderKindID: "custom"))
    }
}
