import OhmCore
import OhmMemory
import SwiftUI

#if os(macOS)
    import OhmAgentRuntime
    import UniformTypeIdentifiers
#endif

/// The ink paper behind onboarding in both light and dark appearance.
struct BrowserSetupPaper: View {
    // MARK: - Static Variables

    /// The paper's own color, for what is written on the white controls that lie on it.
    static let ink = Color(red: BrandColor.ink.red, green: BrandColor.ink.green, blue: BrandColor.ink.blue)

    // MARK: - Body

    var body: some View { Self.ink.ignoresSafeArea() }
}

extension View {
    /// Adapts onboarding controls and text to sit on `BrowserSetupPaper`.
    func browserSetupPaperContent() -> some View {
        environment(\.colorScheme, .dark).tint(.white)
    }

    /// Presents onboarding inside the existing window until setup completes. Of several windows, only the one that
    /// `isOwner` answers for shows it.
    func browserSetupOverlay(
        browser: BrowserStore, sync: BrowserSync, ohm: OhmIntelligenceHost,
        isOwner: @escaping @MainActor () -> Bool = { true }
    ) -> some View {
        modifier(BrowserSetupOverlayModifier(browser: browser, sync: sync, ohm: ohm, isOwner: isOwner))
    }
}

private struct BrowserSetupOverlayModifier: ViewModifier {
    let browser: BrowserStore
    let sync: BrowserSync
    let ohm: OhmIntelligenceHost
    let isOwner: @MainActor () -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ohmAccent) private var ohmAccent

    func body(content: Content) -> some View {
        let isSetup = browser.core.state.setupCompleted == false && isOwner()
        content
            .disabled(isSetup)
            .allowsHitTesting(!isSetup)
            .accessibilityHidden(isSetup)
            .overlay {
                ZStack {
                    if isSetup {
                        BrowserSetupView(browser: browser, sync: sync, ohm: ohm) {
                            _ = try? browser.core.send(
                                StartSetup(workspaceID: browser.family.workspaceID, entry: .manualSetup)
                            )
                            _ = try? browser.core.send(FinishSetup(windowID: browser.windowID))
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityAddTraits(.isModal)
                        .transition(.opacity)
                    }
                }
                // Out here it also covers the setup that is still fading out.
                .allowsHitTesting(isSetup)
                .accessibilityHidden(!isSetup)
            }
            .animation(OhmMotion.resolved(.easeInOut(duration: 0.25), reduceMotion: reduceMotion), value: isSetup)
    }
}

/// First-run onboarding shown inside the main window.
struct BrowserSetupView: View {
    // MARK: - Types

    private enum Step: Equatable {
        case welcome
        case linking
        case space
        case importData
        case aiChoice
        #if os(macOS)
            case connectAI
        #endif
        case home
    }

    private struct ImportedBrowserSummary: Equatable {
        let tabCount: Int
        let spaceCount: Int
        let sourceTitle: String

        var label: String {
            if spaceCount > 1 {
                return tabCount == 1
                    ? String(localized: "Imported 1 tab in \(spaceCount) Spaces from \(sourceTitle)")
                    : String(localized: "Imported \(tabCount) tabs in \(spaceCount) Spaces from \(sourceTitle)")
            }
            return tabCount == 1
                ? String(localized: "Imported 1 tab from \(sourceTitle)")
                : String(localized: "Imported \(tabCount) tabs from \(sourceTitle)")
        }
    }

    // MARK: - Static Variables

    private static let ohmMark = OhmIconBackground.ember.image(side: 192)
    #if os(macOS)
        private static let cardWidth: CGFloat = 480
        private static let agenticSourceNames: Set<String> = ["aside", "dia", "comet"]
        private static let inAppAuthKinds: Set<String> = ["antigravity", "codex", "claude"]
    #else
        private static let cardWidth: CGFloat = 420
    #endif

    private static let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    // MARK: - Variables

    let browser: BrowserStore
    let sync: BrowserSync
    let ohm: OhmIntelligenceHost
    let onComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ohmAccent) private var ohmAccent
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var step: Step = .welcome
    @State private var isCheckingCloud = false
    @State private var starterSpaceID: UUID?
    @State private var starterSpaceIDs: Set<UUID> = []
    @State private var starterWasDisposableSeed = false
    @State private var didImportBrowser = false
    @State private var importedSummary: ImportedBrowserSummary?
    @State private var spaceName = ""
    @FocusState private var isNamingSpace: Bool
    @State private var spaceSymbol = "house"
    @State private var spaceAccent: SpaceAccent = .indigo
    @State private var aiEnabled: Bool = OhmAIFeatures.shared.isEnabled
    @State private var isDefaultBrowser = Self.checkDefaultBrowser()
    @State private var syncsWithICloud = true
    @State private var syncsPasswords = true
    @State private var previouslyPairedIDs: Set<UUID> = []
    @State private var syncExchangeError: String?
    @State private var failedSyncDeviceID: UUID?
    @State private var isRetryingSync = false
    #if os(macOS)
        @State private var showsBrowserImport = false
        @State private var detectedImportSources: [ImportSource] = []
        @State private var isLoadingImportSources = false
        @State private var hasLoadedImportSources = false
        @State private var providerSnapshot: RemoteProviderSettingsSnapshot?
        @State private var isLoadingProviders = false
        @State private var authController = ProviderAuthController()
        @State private var authInputCode = ""
        @State private var copiedHintProviderID: String?
        @State private var externalClients: [ExternalAgentClientStatus] = []
        @State private var isConnectingAgents = false
        @State private var agentConnectMessage: String?
        @State private var agentConnectError: String?
        @State private var externalFolders = ExternalMemoryPreferences.load()
        @State private var detectedNotesFolders: [String] = []
        @State private var choosesNotesFolder = false
        private let bundledToolPath = Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path
        private let isIsolated = BrowserLaunchEnvironment.current.requiresIsolation
    #endif

    /// Whether the window is as narrow as an iPhone, where cards need the width.
    private var isCompact: Bool {
        #if os(iOS)
            horizontalSizeClass == .compact
        #else
            false
        #endif
    }

    private var stepAnimation: Animation? {
        OhmMotion.resolved(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)
    }

    private var stepTransition: AnyTransition {
        reduceMotion ? .opacity : OhmMotion.inPlaceTransition
    }

    private var progressSteps: [Step] {
        #if os(macOS)
            aiEnabled ? [.space, .importData, .aiChoice, .connectAI, .home] : [.space, .importData, .aiChoice, .home]
        #else
            [.space, .importData, .aiChoice, .home]
        #endif
    }

    private var homeBackStep: Step {
        #if os(macOS)
            aiEnabled ? .connectAI : .aiChoice
        #else
            .aiChoice
        #endif
    }

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            setupContent
                .sheet(isPresented: $showsBrowserImport) {
                    OrbitBrowserImportSheet(browser: browser) { tabCount, spaceCount, sourceTitle in
                        importedSummary = ImportedBrowserSummary(
                            tabCount: tabCount,
                            spaceCount: spaceCount,
                            sourceTitle: sourceTitle
                        )
                        didImportBrowser = true
                    }
                }
                .onChange(of: showsBrowserImport) { wasPresented, isPresented in
                    let spacesChanged = Set(browser.spaceModels.map(\.id)) != starterSpaceIDs
                    let selectionChanged = starterSpaceID.map { browser.selectedSpaceID != $0 } ?? false
                    if wasPresented && !isPresented && (spacesChanged || selectionChanged) {
                        didImportBrowser = true
                    }
                }
                .fileImporter(isPresented: $choosesNotesFolder, allowedContentTypes: [.folder]) { result in
                    guard case .success(let url) = result else { return }
                    attachNotesFolder(url.path)
                }
                .onDisappear { authController.cancel() }
        #else
            setupContent
        #endif
    }

    private var setupContent: some View {
        ZStack {
            BrowserSetupPaper()
            GeometryReader { proxy in
                ScrollView {
                    Group {
                        switch step {
                        case .welcome: welcomeStep.transition(stepTransition)
                        case .linking: linkingStep.transition(stepTransition)
                        case .space: spaceStep.transition(stepTransition)
                        case .importData: importStep.transition(stepTransition)
                        case .aiChoice: aiChoiceStep.transition(stepTransition)
                        #if os(macOS)
                            case .connectAI: connectAIStep.transition(stepTransition)
                        #endif
                        case .home: homeStep.transition(stepTransition)
                        }
                    }
                    .padding(.vertical, 24)
                    .padding(.horizontal, isCompact ? 16 : 24)
                    // In the middle while it fits, and scrolling once large text or the keyboard leaves too little room.
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                #if os(iOS)
                    .scrollDismissesKeyboard(.interactively)
                #endif
            }
        }
        .browserSetupPaperContent()
        .onChange(of: ohm.intelligence?.deviceLink.linking) { _, next in
            let hasNewPair =
                ohm.intelligence?.deviceLink.paired.contains { !previouslyPairedIDs.contains($0.id) } == true
            if step == .linking, next == .idle, !hasNewPair, syncExchangeError == nil {
                withAnimation(stepAnimation) { step = .welcome }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.activeNotification)) { _ in
            isDefaultBrowser = Self.checkDefaultBrowser()
        }
    }

    // MARK: - Actions - Steps

    private var welcomeStep: some View {
        VStack(spacing: 28) {
            markView
            Text("Welcome to Ohm")
                .font(.largeTitle.weight(.semibold))
            VStack(spacing: 12) {
                Button(action: beginFresh) {
                    Text("Start Fresh")
                        .fontWeight(.semibold)
                        .foregroundStyle(BrowserSetupPaper.ink)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(isCheckingCloud)

                Button(action: restoreFromSync) {
                    Group {
                        if isCheckingCloud {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Set up from Sync")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(isCheckingCloud)
            }
            .frame(maxWidth: 280)
        }
    }

    @ViewBuilder
    private var linkingStep: some View {
        if let syncExchangeError {
            syncFailureCard(message: syncExchangeError)
        } else {
            BrowserDeviceLinkingView(
                deviceLink: ohm.activate().deviceLink, onLinked: finishAfterLink, liesOnSetupPaper: true
            )
            .frame(height: 460)
            .frame(maxWidth: Self.cardWidth)
            .background(.ultraThinMaterial, in: Self.cardShape)
            .clipShape(Self.cardShape)
        }
    }

    private func syncFailureCard(message: String) -> some View {
        card(showProgress: false) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(OhmStatusTone.danger.color)
            Text("Couldn’t Sync")
                .font(.title2.weight(.semibold))
            Text(verbatim: message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 12) {
                Button(action: retrySyncExchange) {
                    Group {
                        if isRetryingSync {
                            ProgressView().controlSize(.small).tint(BrowserSetupPaper.ink)
                        } else {
                            Text("Retry")
                                .fontWeight(.semibold)
                                .foregroundStyle(BrowserSetupPaper.ink)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(isRetryingSync)

                Button("Start Fresh", action: beginFresh)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .disabled(isRetryingSync)
            }
        }
    }

    private var spaceStep: some View {
        card {
            Text("Your Space").font(.title2.weight(.semibold))
            TextField("Name", text: $spaceName, prompt: Text("Personal"))
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                }
                .focused($isNamingSpace)
                .submitLabel(.continue)
                .onSubmit { advance(from: .space, to: .importData) }
                #if os(macOS)
                    // The icons after it, which take the arrow keys, would have the focus otherwise. On iPhone the
                    // keyboard would cover the colors and icons before anyone saw them.
                    .defaultFocus($isNamingSpace, true, priority: .userInitiated)
                    .task {
                        // The step it replaces gives up the focus only once it has left.
                        try? await Task.sleep(for: .milliseconds(300))
                        if !Task.isCancelled { isNamingSpace = true }
                    }
                #endif
            SpaceAccentPicker(selection: $spaceAccent)
            OrbitSymbolGrid(selection: $spaceSymbol, fill: spaceAccent.color(with: ohmAccent))
            stepButtons(back: .welcome, primary: "Continue") { advance(from: .space, to: .importData) }
        }
    }

    private var importStep: some View {
        card {
            Text("Bring Your Stuff").font(.title2.weight(.semibold))
            VStack(spacing: 12) {
                #if os(macOS)
                    browserImportSection
                #endif
                passwordImportSection
            }
            stepButtons(back: .space, primary: "Continue") {
                advance(from: .importData, to: .aiChoice)
            }
        }
        #if os(macOS)
            .task { await loadImportSources() }
        #endif
    }

    #if os(macOS)
        private var browserImportSection: some View {
            sectionBox {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: didImportBrowser ? "checkmark.circle.fill" : "square.and.arrow.down")
                        .font(.title3)
                        .foregroundStyle(didImportBrowser ? OhmStatusTone.success.color : .primary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Other Browsers").font(.headline)
                        if let importedSummary {
                            Text(verbatim: importedSummary.label)
                                .font(.caption)
                                .foregroundStyle(OhmStatusTone.success.color)
                        } else if didImportBrowser {
                            Text("Imported browser data")
                                .font(.caption)
                                .foregroundStyle(OhmStatusTone.success.color)
                        } else if isLoadingImportSources {
                            Text("Looking for installed browsers…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if hasLoadedImportSources && detectedImportSources.isEmpty {
                            Text("No other browsers found")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Spaces, tabs, bookmarks, and passwords")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Import from Browser…") { showsBrowserImport = true }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .fixedSize()
                }
                if !detectedImportSources.isEmpty {
                    let previewSources = Array(detectedImportSources.prefix(5))
                    let overflowCount = max(0, detectedImportSources.count - previewSources.count)
                    HStack(spacing: 6) {
                        ForEach(previewSources, id: \.tag) { source in
                            HStack(spacing: 4) {
                                Image(systemName: source.symbol)
                                    .font(.caption2)
                                Text(verbatim: source.title)
                                    .font(.caption2.weight(.medium))
                            }
                            .foregroundStyle(
                                Self.agenticSourceNames.contains(source.name) ? Color.white : Color.secondary
                            )
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background {
                                Capsule().fill(
                                    Self.agenticSourceNames.contains(source.name)
                                        ? Color.white.opacity(0.20)
                                        : Color.white.opacity(0.08)
                                )
                            }
                        }
                        if overflowCount > 0 {
                            Text("+\(overflowCount)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    #endif

    private var passwordImportSection: some View {
        sectionBox {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "key.horizontal")
                    .font(.title3)
                    .foregroundStyle(.primary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Passwords").font(.headline)
                    Text("Transfer from Apple Passwords or another manager")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Import…", action: openPasswordsImport)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .fixedSize()
            }
        }
    }

    private var aiChoiceStep: some View {
        card {
            Text("AI in Ohm").font(.title2.weight(.semibold))
            VStack(spacing: 12) {
                aiChoiceCard(
                    title: "Ohm with AI",
                    subtitle: "Agents, memory, and your AI providers.",
                    symbol: "sparkles",
                    isSelected: aiEnabled
                ) {
                    setAIEnabled(true)
                }
                aiChoiceCard(
                    title: "Browser Only (No AI)",
                    subtitle:
                        "Pure fast browser. Hides Agents and all AI settings; keeps Ohm lighter. Turn on anytime in Settings.",
                    symbol: "globe",
                    isSelected: !aiEnabled
                ) {
                    setAIEnabled(false)
                }
            }
            #if !os(macOS)
                if aiEnabled {
                    Text("You can link a Mac later to use local AI providers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            #endif
            stepButtons(back: .importData, primary: "Continue") {
                setAIEnabled(aiEnabled)
                withAnimation(stepAnimation) {
                    #if os(macOS)
                        step = aiEnabled ? .connectAI : .home
                    #else
                        step = .home
                    #endif
                }
            }
        }
    }

    private func aiChoiceCard(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        symbol: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? .white : .secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.14) : Color.white.opacity(0.05))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.14), lineWidth: isSelected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    #if os(macOS)
        private var connectAIStep: some View {
            card {
                Text("Connect AI").font(.title2.weight(.semibold))
                ScrollView {
                    VStack(spacing: 14) {
                        providersSection
                        externalAgentsSection
                        memoryFoldersSection
                    }
                    .padding(.vertical, 2)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 390)
                // Return belongs to the code being typed while a sign-in waits for one.
                stepButtons(back: .aiChoice, primary: "Continue", takesReturn: !authController.acceptsInput) {
                    authController.cancel()
                    advance(from: .connectAI, to: .home)
                }
            }
            .task { await loadAISetup() }
            .onDisappear { authController.cancel() }
        }

        private var providersSection: some View {
            let providers = orderedProviders
            return sectionBox {
                HStack {
                    Text("AI Providers").font(.headline)
                    Spacer()
                    if isLoadingProviders {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Check Again", systemImage: "arrow.clockwise") {
                            Task { await loadProviders(forceRefresh: true) }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Check Again")
                    }
                }
                if providers.isEmpty && !isLoadingProviders {
                    Text("Install Claude Code, Codex, Antigravity, OpenCode, or Pi to ask on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 8) {
                        ForEach(providers) { provider in
                            providerRow(provider)
                        }
                    }
                }
            }
        }

        private func providerRow(_ provider: RemoteProviderStatus) -> some View {
            let isReady = provider.state == .authenticated
            let isAuthHere = authController.activeProviderID == provider.id
            let isBusyHere = isAuthHere && authController.isBusy
            return VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    OrbitProviderIcon(
                        providerID: provider.baseKindID,
                        fallbackSymbol: provider.symbol,
                        size: 20,
                        muted: !provider.isInstalled
                    )
                    .frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: provider.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Self.providerDotColor(for: provider))
                                .frame(width: 6, height: 6)
                            Text(verbatim: isReady ? String(localized: "Ready") : provider.compactStatusLine)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    providerAction(provider, isReady: isReady, isBusyHere: isBusyHere)
                }
                if isAuthHere {
                    providerAuthInline(provider, isBusyHere: isBusyHere)
                }
            }
            .padding(.vertical, 3)
        }

        @ViewBuilder
        private func providerAction(_ provider: RemoteProviderStatus, isReady: Bool, isBusyHere: Bool) -> some View {
            if isReady {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(OhmStatusTone.success.color)
                    Text("Ready")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(OhmStatusTone.success.color)
                }
            } else if isBusyHere {
                Button("Cancel") { authController.cancel() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else if provider.isInstalled, Self.inAppAuthKinds.contains(provider.baseKindID),
                let executablePath = Self.executablePath(for: provider)
            {
                Button("Sign In") {
                    startProviderSignIn(provider, executablePath: executablePath)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(authController.isBusy)
            } else if provider.isInstalled, let hint = provider.signInHint {
                Button(copiedHintProviderID == provider.id ? "Copied" : "Copy Sign-In") {
                    OrbitSettingsPlatform.copyToPasteboard(hint)
                    copiedHintProviderID = provider.id
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }

        @ViewBuilder
        private func providerAuthInline(_ provider: RemoteProviderStatus, isBusyHere: Bool) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                if isBusyHere {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        if let status = authController.statusMessage {
                            Text(verbatim: status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        if let url = authController.authorizationURL {
                            Button("Open") { authController.openAuthorizationURL() }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            Button("Copy Link") { OrbitSettingsPlatform.copyToPasteboard(url.absoluteString) }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                    }
                    if authController.acceptsInput {
                        HStack(spacing: 6) {
                            let placeholder =
                                authController.inputPrompt
                                ?? String(localized: authController.inputKind == .apiKey ? "API key" : "Paste code")
                            Group {
                                if authController.inputKind == .apiKey {
                                    SecureField(placeholder, text: $authInputCode, prompt: Text(verbatim: placeholder))
                                } else {
                                    TextField(placeholder, text: $authInputCode, prompt: Text(verbatim: placeholder))
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { submitAuthInput() }
                            Button {
                                submitAuthInput()
                            } label: {
                                Text("Connect").foregroundStyle(BrowserSetupPaper.ink)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(authInputCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                } else if let error = authController.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(OhmStatusTone.danger.color)
                } else if authController.phase == .succeeded, let status = authController.statusMessage {
                    Label(status, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(OhmStatusTone.success.color)
                }
            }
            .padding(.leading, 34)
        }

        private var externalAgentsSection: some View {
            let detected = externalClients.filter(\.isDetected)
            let allConnected = !detected.isEmpty && detected.allSatisfy(\.isRegistered)
            return sectionBox {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("External Agent Harnesses").font(.headline)
                        if detected.isEmpty {
                            Text("No external agents detected on this Mac")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(verbatim: detected.map(\.displayName).joined(separator: ", "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 8)
                    if isConnectingAgents {
                        ProgressView().controlSize(.small)
                    } else if allConnected {
                        Label("Connected", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(OhmStatusTone.success.color)
                    } else if !detected.isEmpty {
                        Button("Connect Ohm to Detected Agents") {
                            Task { await connectDetectedAgents() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isIsolated)
                    }
                }
                if isIsolated && !detected.isEmpty {
                    Text("Disabled during isolated test sessions.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let agentConnectError {
                    Label(agentConnectError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(OhmStatusTone.danger.color)
                } else if let agentConnectMessage {
                    Label(agentConnectMessage, systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(OhmStatusTone.success.color)
                }
            }
        }

        private var memoryFoldersSection: some View {
            sectionBox {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Agentic Browser & Notes Folders").font(.headline)
                        Text("Recall read-only notes and context alongside Ohm memory")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("Choose Folder…") { choosesNotesFolder = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                if !detectedNotesFolders.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(detectedNotesFolders, id: \.self) { folder in
                            HStack(spacing: 8) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(verbatim: Self.displayFolderName(folder))
                                    .font(.caption)
                                    .lineLimit(1)
                                    .help(folder)
                                Spacer(minLength: 8)
                                Button("Attach") { attachNotesFolder(folder) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                            }
                        }
                    }
                }
                if !externalFolders.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(externalFolders, id: \.self) { folder in
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(OhmStatusTone.success.color)
                                Text(verbatim: Self.displayFolderName(folder))
                                    .font(.caption)
                                    .lineLimit(1)
                                    .help(folder)
                                Spacer(minLength: 8)
                                Button("Remove") { removeNotesFolder(folder) }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }

        private var orderedProviders: [RemoteProviderStatus] {
            let all = providerSnapshot?.providers ?? []
            let installed = all.filter(\.isInstalled)
            return installed.isEmpty ? Array(all.prefix(4)) : installed
        }
    #endif

    private var homeStep: some View {
        card {
            Text("Make It Home").font(.title2.weight(.semibold))
            if !isDefaultBrowser {
                Button("Set as Default Browser", action: requestDefaultBrowser)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
            VStack(spacing: 14) {
                Toggle("iCloud Sync", isOn: $syncsWithICloud)
                Toggle("Passwords", isOn: $syncsPasswords)
            }
            .toggleStyle(.switch)
            .tint(OhmStatusTone.success.color)
            #if !os(macOS)
                if aiEnabled {
                    Text("Link a Mac in Settings anytime to use local AI providers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            #endif
            stepButtons(back: homeBackStep, primary: "Start Browsing", action: finishFresh)
        }
    }

    @ViewBuilder
    private var markView: some View {
        if let cgImage = Self.ohmMark {
            Image(decorative: cgImage, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 84, height: 84)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 56, weight: .light))
        }
    }

    private func card<Content: View>(showProgress: Bool = true, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 18) {
            if showProgress {
                progressIndicator
            }
            content()
        }
        .padding(isCompact ? 20 : 28)
        .frame(maxWidth: Self.cardWidth)
        .background(.ultraThinMaterial, in: Self.cardShape)
    }

    private var progressIndicator: some View {
        HStack(spacing: 6) {
            ForEach(progressSteps, id: \.self) { candidate in
                Capsule()
                    .fill(candidate == step ? Color.white : Color.white.opacity(0.28))
                    .frame(width: candidate == step ? 18 : 6, height: 6)
            }
        }
        .accessibilityHidden(true)
    }

    private func sectionBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.06))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            }
    }

    private func stepButtons(
        back: Step, primary: LocalizedStringKey, takesReturn: Bool = true, action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Button("Back") {
                #if os(macOS)
                    if step == .connectAI { authController.cancel() }
                #endif
                withAnimation(stepAnimation) { step = back }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .keyboardShortcut(.cancelAction)
            Button(action: action) {
                Text(primary)
                    .fontWeight(.semibold)
                    .foregroundStyle(BrowserSetupPaper.ink)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(takesReturn ? .defaultAction : nil)
        }
    }

    /// Goes on to `next`, once: Return in a field answers both the field and the step's button.
    private func advance(from current: Step, to next: Step) {
        guard step == current else { return }
        withAnimation(stepAnimation) { step = next }
    }

    // MARK: - Actions - Sync

    private func restoreFromSync() {
        guard !isCheckingCloud else { return }
        syncExchangeError = nil
        failedSyncDeviceID = nil
        isCheckingCloud = true
        Task {
            let outcome = await sync.cloud.restoreFromCloud()
            isCheckingCloud = false
            if outcome == .restored {
                onComplete()
                return
            }
            let deviceLink = ohm.activate().deviceLink
            previouslyPairedIDs = Set(deviceLink.paired.map(\.id))
            deviceLink.startLinking()
            withAnimation(stepAnimation) { step = .linking }
        }
    }

    private func finishAfterLink() async {
        let deviceLink = ohm.activate().deviceLink
        guard
            let linked = deviceLink.paired.first(where: { !previouslyPairedIDs.contains($0.id) })
                ?? deviceLink.paired.first
        else {
            failedSyncDeviceID = nil
            syncExchangeError = String(localized: "No linked device was found to sync from.")
            return
        }
        await performSyncExchange(with: linked.id, using: deviceLink)
    }

    private func retrySyncExchange() {
        guard !isRetryingSync else { return }
        let deviceLink = ohm.activate().deviceLink
        guard
            let targetID = failedSyncDeviceID
                ?? deviceLink.paired.first(where: { !previouslyPairedIDs.contains($0.id) })?.id
                ?? deviceLink.paired.first?.id
        else {
            previouslyPairedIDs = Set(deviceLink.paired.map(\.id))
            syncExchangeError = nil
            deviceLink.startLinking()
            return
        }
        isRetryingSync = true
        Task {
            defer { isRetryingSync = false }
            await performSyncExchange(with: targetID, using: deviceLink)
        }
    }

    private func performSyncExchange(with deviceID: UUID, using deviceLink: DeviceLinkSessionStore) async {
        do {
            try await deviceLink.exchangeAfterLink(deviceID)
            syncExchangeError = nil
            failedSyncDeviceID = nil
            onComplete()
        } catch {
            failedSyncDeviceID = deviceID
            syncExchangeError = error.localizedDescription
        }
    }

    // MARK: - Actions - Fresh Setup

    private func beginFresh() {
        syncExchangeError = nil
        failedSyncDeviceID = nil
        if starterSpaceID == nil {
            starterSpaceID = browser.shownSpace?.id
            starterSpaceIDs = Set(browser.spaceModels.map(\.id))
            starterWasDisposableSeed = browser.workspaceModel?.isDisposableSeed == true
        }
        if let starterSpaceID,
            let space = browser.spaceModels.first(where: { $0.id == starterSpaceID }),
            spaceName.isEmpty
        {
            spaceName = space.settings.name
            spaceSymbol = space.settings.symbol
            spaceAccent = space.settings.accent
        }
        withAnimation(stepAnimation) { step = .space }
    }

    private func setAIEnabled(_ enabled: Bool) {
        aiEnabled = enabled
        OhmAIFeatures.shared.setEnabled(enabled)
    }

    private func finishFresh() {
        let spacesChanged = Set(browser.spaceModels.map(\.id)) != starterSpaceIDs
        let seedReplaced = starterWasDisposableSeed && browser.workspaceModel?.isDisposableSeed == false
        if !didImportBrowser,
            !spacesChanged,
            !seedReplaced,
            let starterSpaceID,
            browser.selectedSpaceID == starterSpaceID,
            let space = browser.spaceModels.first(where: { $0.id == starterSpaceID })
        {
            let trimmed = spaceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? space.settings.name : trimmed
            let symbol = spaceSymbol.isEmpty ? space.settings.symbol : spaceSymbol
            browser.updateSpaceIdentity(starterSpaceID, name: name, symbol: symbol, accent: spaceAccent)
        }
        if UserDefaults.standard.object(forKey: OhmAIFeatures.storageKey) == nil {
            setAIEnabled(aiEnabled)
        }
        sync.setOn(syncsWithICloud)
        PasswordSync.shared.isOn = syncsPasswords
        onComplete()
    }

    // MARK: - Actions - Import & Platform

    private func openPasswordsImport() {
        #if os(macOS)
            OrbitSettingsPlatform.openApplePasswordsApp()
        #else
            if let passwordsURL = URL(string: "passwords://") {
                UIApplication.shared.open(passwordsURL) { opened in
                    guard !opened, let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
                    UIApplication.shared.open(settingsURL)
                }
            } else if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(settingsURL)
            }
        #endif
    }

    private func requestDefaultBrowser() {
        #if os(macOS)
            Task {
                try? await BrowserPlatformDefaultBrowserSystem.requestDefault()
                isDefaultBrowser = Self.checkDefaultBrowser()
            }
        #else
            let raw: String
            if #available(iOS 18.2, *) {
                raw = UIApplication.openDefaultApplicationsSettingsURLString
            } else {
                raw = UIApplication.openSettingsURLString
            }
            if let url = URL(string: raw) { UIApplication.shared.open(url) }
        #endif
    }

    #if os(macOS)
        private func loadImportSources() async {
            guard !hasLoadedImportSources, !isLoadingImportSources else { return }
            isLoadingImportSources = true
            let core = browser.core
            let found = await Task.detached(priority: .userInitiated) {
                (try? core.query(InstalledImportSources())) ?? []
            }.value
            detectedImportSources = found
            isLoadingImportSources = false
            hasLoadedImportSources = true
        }

        private func loadAISetup() async {
            guard !isIsolated else { return }
            async let providersTask: Void = loadProviders(forceRefresh: false)
            async let clientsTask = Task.detached(priority: .userInitiated) {
                ExternalAgentSetup().detectClients()
            }.value
            async let foldersTask = Task.detached(priority: .utility) {
                Self.discoverNotesFolders()
            }.value
            _ = await providersTask
            externalClients = await clientsTask
            let attached = Set(externalFolders)
            detectedNotesFolders = (await foldersTask).filter { !attached.contains($0) }
        }

        private func loadProviders(forceRefresh: Bool) async {
            guard !isIsolated else { return }
            isLoadingProviders = true
            defer { isLoadingProviders = false }
            let ask = ohm.activate().ask
            await ask.refreshProviders()
            let result = await ask.fetchProviderSettings(scope: .thisMac, forceRefresh: forceRefresh)
            providerSnapshot = result.snapshot
        }

        private func startProviderSignIn(_ provider: RemoteProviderStatus, executablePath: String) {
            guard !isIsolated else { return }
            let method =
                switch provider.baseKindID {
                case "antigravity": provider.authMethod ?? AntigravityAuthMethod.oauthPersonal.rawValue
                case "codex":
                    provider.authMethod.flatMap(ProviderAuthController.CodexAuthMethod.init(rawValue:))?.rawValue
                        ?? ProviderAuthController.CodexAuthMethod.chatgpt.rawValue
                default:
                    provider.authMethod.flatMap(ProviderAuthController.ClaudeAuthMethod.init(rawValue:))?.rawValue
                        ?? ProviderAuthController.ClaudeAuthMethod.claudeai.rawValue
                }
            authInputCode = ""
            authController.startSignIn(
                ProviderAuthController.SignInRequest(
                    providerID: provider.id,
                    baseKindID: provider.baseKindID,
                    executablePath: executablePath,
                    method: method,
                    homePath: HarnessDiscovery.expandTildePath(provider.homePath),
                    gcpProject: provider.gcpProject,
                    gcpLocation: provider.gcpLocation,
                    hasSavedAPIKey: provider.baseKindID == "antigravity" && provider.hasAPIKey
                )
            ) {
                await loadProviders(forceRefresh: true)
            }
        }

        private func submitAuthInput() {
            let code = authInputCode
            authInputCode = ""
            authController.submitInput(code)
        }

        private func connectDetectedAgents() async {
            guard !isConnectingAgents, !isIsolated else { return }
            isConnectingAgents = true
            agentConnectError = nil
            agentConnectMessage = nil
            let tool = bundledToolPath
            let outcome = await Task.detached(priority: .userInitiated) {
                Result {
                    let setup = ExternalAgentSetup()
                    let result = try setup.connect(target: .allDetected, scope: .user, bundledBinaryPath: tool)
                    let updated = setup.detectClients()
                    return (result, updated)
                }
            }.value
            switch outcome {
            case .success(let (result, updated)):
                externalClients = updated
                let count = result.clients.count
                agentConnectMessage =
                    count == 1
                    ? String(localized: "Connected Ohm to 1 detected agent.")
                    : String(localized: "Connected Ohm to \(count) detected agents.")
            case .failure(let error):
                agentConnectError = error.localizedDescription
            }
            isConnectingAgents = false
        }

        private func attachNotesFolder(_ path: String) {
            let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
            guard !externalFolders.contains(normalized) else { return }
            externalFolders.append(normalized)
            ExternalMemoryPreferences.save(externalFolders)
            externalFolders = ExternalMemoryPreferences.load()
            let attached = Set(externalFolders)
            detectedNotesFolders.removeAll { attached.contains($0) }
        }

        private func removeNotesFolder(_ path: String) {
            externalFolders.removeAll { $0 == path }
            ExternalMemoryPreferences.save(externalFolders)
            externalFolders = ExternalMemoryPreferences.load()
            let attached = Set(externalFolders)
            detectedNotesFolders = Self.discoverNotesFolders().filter { !attached.contains($0) }
        }

        nonisolated private static func discoverNotesFolders() -> [String] {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let candidates = [
                "\(home)/Library/Application Support/Aside",
                "\(home)/Library/Mobile Documents/iCloud~md~obsidian/Documents",
                "\(home)/Documents/Obsidian",
                "\(home)/Documents/Notes",
                "\(home)/Notes",
            ]
            let fm = FileManager.default
            return candidates.compactMap { candidate in
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: candidate, isDirectory: &isDir), isDir.boolValue else { return nil }
                return URL(fileURLWithPath: candidate).standardizedFileURL.path
            }
        }

        private static func displayFolderName(_ path: String) -> String {
            let url = URL(fileURLWithPath: path)
            if path.contains("iCloud~md~obsidian") { return "Obsidian (iCloud)" }
            return url.lastPathComponent
        }

        private static func executablePath(for provider: RemoteProviderStatus) -> String? {
            HarnessDiscovery.expandTildePath(provider.customBinaryPath) ?? provider.detectedBinaryPath
        }

        private static func providerDotColor(for provider: RemoteProviderStatus) -> Color {
            if provider.isInstalled, !provider.isEnabled { return .secondary.opacity(0.55) }
            return switch provider.state {
            case .authenticated: OhmStatusTone.success.color
            case .configured, .unauthenticated: OhmStatusTone.warning.color
            case .unavailable, .broken: OhmStatusTone.danger.color.opacity(0.85)
            case .unknown, .timedOut: .secondary.opacity(0.65)
            }
        }
    #endif

    private static var activeNotification: Notification.Name {
        #if os(macOS)
            NSApplication.didBecomeActiveNotification
        #else
            UIApplication.didBecomeActiveNotification
        #endif
    }

    private static func checkDefaultBrowser() -> Bool {
        #if os(macOS)
            (try? BrowserPlatformDefaultBrowserSystem.checkStatus()) ?? false
        #else
            if #available(iOS 18.2, *) { return (try? UIApplication.shared.isDefault(.webBrowser)) ?? false }
            return false
        #endif
    }
}
