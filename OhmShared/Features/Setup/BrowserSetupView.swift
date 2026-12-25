import OhmCore
import SwiftUI

/// The ink paper behind onboarding in both light and dark appearance.
struct BrowserSetupPaper: View {
    // MARK: - Body

    var body: some View {
        let ink = BrandColor.ink
        Color(red: ink.red, green: ink.green, blue: ink.blue)
            .ignoresSafeArea()
    }
}

extension View {
    /// Adapts onboarding controls and text to sit on `BrowserSetupPaper`.
    func browserSetupPaperContent() -> some View {
        environment(\.colorScheme, .dark).tint(.white)
    }

    /// Presents sync-first onboarding inside the existing window until setup completes.
    func browserSetupOverlay(browser: BrowserStore, sync: BrowserSync, ohm: OhmIntelligenceHost) -> some View {
        modifier(BrowserSetupOverlayModifier(browser: browser, sync: sync, ohm: ohm))
    }
}

private struct BrowserSetupOverlayModifier: ViewModifier {
    let browser: BrowserStore
    let sync: BrowserSync
    let ohm: OhmIntelligenceHost

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if browser.core.state.setupCompleted == false {
                    BrowserSetupView(browser: browser, sync: sync, ohm: ohm) {
                        _ = try? browser.core.send(
                            StartSetup(workspaceID: browser.family.workspaceID, entry: .manualSetup)
                        )
                        _ = try? browser.core.send(FinishSetup(windowID: browser.windowID))
                    }
                    .transition(.opacity)
                }
            }
            .animation(
                OhmMotion.resolved(.easeInOut(duration: 0.25), reduceMotion: reduceMotion),
                value: browser.core.state.setupCompleted
            )
    }
}

/// Sync-first onboarding shown on genuine first run inside the main window.
struct BrowserSetupView: View {
    // MARK: - Types

    private enum Step {
        case welcome
        case linking
        case space
        case home
    }

    // MARK: - Static Variables

    private static let ohmMark = OhmIconBackground.ember.image(side: 192)
    private static let cardWidth: CGFloat = 420
    private static let stepTransition: AnyTransition =
        .opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale)))

    // MARK: - Variables

    let browser: BrowserStore
    let sync: BrowserSync
    let ohm: OhmIntelligenceHost
    let onComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Step = .welcome
    @State private var isCheckingCloud = false
    @State private var starterSpaceID: UUID?
    @State private var starterSpaceIDs: Set<UUID> = []
    @State private var starterWasDisposableSeed = false
    @State private var didImportBrowser = false
    @State private var spaceName = ""
    @State private var spaceSymbol = "house"
    @State private var spaceAccent: SpaceAccent = .indigo
    @State private var isDefaultBrowser = Self.checkDefaultBrowser()
    @State private var syncsWithICloud = true
    @State private var syncsPasswords = true
    @State private var previouslyPairedIDs: Set<UUID> = []
    @State private var syncExchangeError: String?
    @State private var failedSyncDeviceID: UUID?
    @State private var isRetryingSync = false
    #if os(macOS)
        @State private var showsBrowserImport = false
    #endif

    private var stepAnimation: Animation? {
        OhmMotion.resolved(.easeInOut(duration: 0.2), reduceMotion: reduceMotion)
    }

    private var stepTransition: AnyTransition {
        reduceMotion ? .opacity : Self.stepTransition
    }

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            setupContent
                .sheet(isPresented: $showsBrowserImport) {
                    OrbitBrowserImportSheet(browser: browser)
                }
                .onChange(of: showsBrowserImport) { wasPresented, isPresented in
                    let spacesChanged = Set(browser.spaceModels.map(\.id)) != starterSpaceIDs
                    let selectionChanged = starterSpaceID.map { browser.selectedSpaceID != $0 } ?? false
                    if wasPresented && !isPresented && (spacesChanged || selectionChanged) {
                        didImportBrowser = true
                    }
                }
        #else
            setupContent
        #endif
    }

    private var setupContent: some View {
        ZStack {
            BrowserSetupPaper()
            Group {
                switch step {
                case .welcome: welcomeStep.transition(stepTransition)
                case .linking: linkingStep.transition(stepTransition)
                case .space: spaceStep.transition(stepTransition)
                case .home: homeStep.transition(stepTransition)
                }
            }
            .padding(24)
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

    private var welcomeStep: some View {
        VStack(spacing: 28) {
            markView
            Text("Welcome to Ohm")
                .font(.largeTitle.weight(.semibold))
            VStack(spacing: 12) {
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
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isCheckingCloud)

                Button("Start Fresh", action: beginFresh)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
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
            BrowserDeviceLinkingView(deviceLink: ohm.activate().deviceLink, onLinked: finishAfterLink)
                .environment(\.colorScheme, .dark)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(maxWidth: Self.cardWidth, maxHeight: 380)
        }
    }

    private func syncFailureCard(message: String) -> some View {
        card {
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
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Retry")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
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
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 12) {
                ForEach(SpaceAccent.all, id: \.self) { accent in
                    let isSelected = accent == spaceAccent
                    Button {
                        spaceAccent = accent
                    } label: {
                        Circle()
                            .fill(Self.swatchColor(for: accent))
                            .frame(width: 28, height: 28)
                            .overlay {
                                if isSelected { Circle().stroke(.white, lineWidth: 2.5).padding(-3) }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: accent.name.capitalized))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            OrbitSymbolGrid(selection: $spaceSymbol)
            stepButtons(back: .welcome, primary: "Continue") {
                withAnimation(stepAnimation) { step = .home }
            }
        }
    }

    private var homeStep: some View {
        card {
            Text("Make It Home").font(.title2.weight(.semibold))
            if !isDefaultBrowser {
                Button("Set as Default Browser", action: requestDefaultBrowser)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
            #if os(macOS)
                Button("Import from Browser…") { showsBrowserImport = true }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            #endif
            VStack(spacing: 14) {
                Toggle("iCloud Sync", isOn: $syncsWithICloud)
                Toggle("Passwords", isOn: $syncsPasswords)
            }
            .toggleStyle(.switch)
            stepButtons(back: .space, primary: "Start Browsing", action: finishFresh)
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

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 20, content: content)
            .padding(28)
            .frame(maxWidth: Self.cardWidth)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func stepButtons(back: Step, primary: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Button("Back") { withAnimation(stepAnimation) { step = back } }
                .buttonStyle(.bordered)
                .controlSize(.large)
            Button(primary, action: action)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Actions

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
        sync.setOn(syncsWithICloud)
        PasswordSync.shared.isOn = syncsPasswords
        onComplete()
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

    private static func swatchColor(for accent: SpaceAccent) -> Color {
        let swatch = accent.legacyColors.first { !$0.matches(.ink) } ?? accent.legacyColors.first ?? .indigo
        return Color(red: swatch.red, green: swatch.green, blue: swatch.blue)
    }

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
