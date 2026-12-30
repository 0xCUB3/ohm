import SwiftUI
import UIKit

/// A window's way into Private Browsing and out of it, which its scene owns.
///
/// It stays one object while the window shows its browser, so views it is
/// handed to compare equal, as ones with a closure never do, and aren't made
/// again whenever the window is.
@MainActor
final class MobilePrivateBrowsingSwitch {
    let toggle: () -> Void
    /// Opens an address there, or nil inside Private Browsing itself.
    let open: ((URL) -> Void)?

    init(toggle: @escaping () -> Void, open: ((URL) -> Void)?) {
        self.toggle = toggle
        self.open = open
    }
}

/// Top-level Orbit Browser mobile shell switching cleanly between `OrbitIPadShellView`
/// (`.regular` width) and `OrbitIPhoneShellView` (`.compact` width) while preserving
/// all Core lifecycle, content blocking, downloads, Settings, private browsing,
/// onboarding handoff, and hardware keyboard command integration.
struct OrbitMobileShellView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let dataDeleter: any BrowserSpaceDataDeleting
    let transientBrowsing: BrowserTransientBrowsingCoordinator

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.layoutDirection) private var layoutDirection

    @State private var privateBrowsing: MobilePrivateBrowsingSwitch
    @State private var windowWidth: CGFloat = 0
    @State private var keyboardOverlap: CGFloat = 0

    private var browser: BrowserStore { model.browser }
    private var isCompact: Bool { horizontalSizeClass != .regular }

    // MARK: - Initializers

    init(
        model: MobileBrowserRootModel,
        dataDeleter: any BrowserSpaceDataDeleting,
        transientBrowsing: BrowserTransientBrowsingCoordinator,
        togglePrivateBrowsing: @escaping () -> Void,
        openInPrivateBrowsing: ((URL) -> Void)? = nil
    ) {
        self.model = model
        self.dataDeleter = dataDeleter
        self.transientBrowsing = transientBrowsing
        _privateBrowsing = State(
            initialValue: MobilePrivateBrowsingSwitch(toggle: togglePrivateBrowsing, open: openInPrivateBrowsing))
    }

    // MARK: - Body

    var body: some View {
        OrbitMobileShellStack(
            model: model, transientBrowsing: transientBrowsing, isCompact: isCompact, windowWidth: windowWidth,
            keyboardOverlap: keyboardOverlap, privateBrowsing: privateBrowsing
        )
        .focusedSceneValue(
            \.mobileBrowserCommandContext,
            MobileBrowserCommandContext(
                model: model, transientBrowsing: transientBrowsing, layoutDirection: layoutDirection,
                toggleSidebar: { if !isCompact { model.toggleSidebar() } },
                togglePrivateBrowsing: privateBrowsing.toggle, openInPrivateBrowsing: privateBrowsing.open)
        )
        .modifier(OrbitMobileShellSheets(model: model, dataDeleter: dataDeleter))
        .environment(\.liveSessionWindowID, browser.windowID)
        .onChange(of: isCompact, initial: true) { _, isCompact in model.isWide = !isCompact }
        .modifier(
            MobileDownloadRiskConfirmationModifier(
                confirmation: model.pages.downloadRiskConfirmation,
                profileIDs: Set(browser.spaceModels.map(\.profileID)))
        )
        .modifier(MobileBrowserRootLifecycleModifier(model: model))
        .modifier(
            OrbitMobileShellObservers(
                model: model, transientBrowsing: transientBrowsing, windowWidth: $windowWidth,
                keyboardOverlap: $keyboardOverlap))
    }
}

/// The window's browser and what lies over it. It reads the presentation,
/// which changes with every letter typed, and hands the shells only the parts
/// they show, so typing makes nothing under the field again.
private struct OrbitMobileShellStack: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let isCompact: Bool
    let windowWidth: CGFloat
    let keyboardOverlap: CGFloat
    let privateBrowsing: MobilePrivateBrowsingSwitch

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pages: MobileBrowserPageStore { model.pages }

    // MARK: - Body

    var body: some View {
        let presentation = model.presentation
        let isComposing = presentation.isComposing
        let hasDownloads = !model.selectedUtilityDownloads.isEmpty
        ZStack {
            Group {
                if isCompact {
                    OrbitIPhoneShellView(
                        model: model,
                        transientBrowsing: transientBrowsing,
                        hasActiveDownloads: hasDownloads,
                        presentedBars: presentation.bars,
                        isKeyboardShown: presentation.isKeyboardShown,
                        canAsk: presentation.conversation != nil,
                        privateBrowsing: privateBrowsing
                    )
                    .equatable()
                } else {
                    OrbitIPadShellView(
                        model: model,
                        transientBrowsing: transientBrowsing,
                        hasActiveDownloads: hasDownloads,
                        isComposing: isComposing,
                        privateBrowsing: privateBrowsing
                    )
                    .equatable()
                }
            }
            .accessibilityHidden(isComposing && (isCompact || model.showsSidebar))
            // On iPad the toolbar and its tabs keep working around the field.
            .allowsHitTesting(!isComposing || !isCompact && !model.showsSidebar)

            if !model.selectedSpaceIsLocked, !isComposing,
                let picker = pages.activePage?.elementPicker, picker.isActive
            {
                BrowserElementPickerBar(picker: picker)
                    .id(ObjectIdentifier(picker))
                    .padding(
                        .bottom,
                        isCompact && verticalSizeClass != .compact ? OrbitMobileTokens.iphoneCapsuleHeight + 18 : 0
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .zIndex(20)
            }

            OrbitMobileAddressPresenter(
                isPresented: isComposing,
                skipsClosingMorph: model.presentation.promptWantsFocus || model.presentation.stage == .agents
            ) { isOpen in
                OrbitMobileAddressView(
                    model: model,
                    isOpen: isOpen,
                    isCompact: isCompact,
                    floatsOverPage: !isCompact && model.showsSidebar,
                    windowWidth: windowWidth,
                    keyboardOverlap: keyboardOverlap,
                    toggleLayout: isCompact ? nil : { model.toggleSidebar() },
                    togglePrivateBrowsing: privateBrowsing.toggle
                )
            }
            .zIndex(30)

            Group {
                if !model.selectedSpaceIsLocked, let notice = pages.notices.shown {
                    OrbitMobileNoticeToastView(notice: notice)
                        .padding(.horizontal, 16)
                        .padding(
                            .top,
                            isCompact ? 10 : (model.showsSidebar ? 12 : OrbitMobileTokens.ipadTopbarHeight + 8)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(notice.action != nil)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .zIndex(40)
                }
            }
            .animation(reduceMotion ? nil : OrbitMobileTokens.contentMotion, value: pages.notices.shown)
        }
    }

}

/// The window's one sheet, and another Mac's page or screen over everything.
private struct OrbitMobileShellSheets: ViewModifier {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let dataDeleter: any BrowserSpaceDataDeleting

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(OhmMobileAccentColor.storageKey) private var accentColor = OhmMobileAccentColor.ohm

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }

    /// The one sheet up, driven directly by `model.presentation.modal`.
    private var sheet: Binding<BrowserPresentation.Sheet?> {
        let shown = model.presentation.sheet
        return Binding(
            get: { if case .sheet(let sheet)? = model.presentation.modal { sheet } else { nil } },
            set: {
                if $0 == nil, let shown, model.presentation.modal == .sheet(shown) {
                    model.send(.dismissed(shown))
                }
            }
        )
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .sheet(item: sheet) {
                sheetContent(for: $0)
                    .tint(accentColor.tintColor)
                    .environment(\.ohmAccent, accentColor.tintColor ?? .accentColor)
            }
            .fullScreenCover(item: liveSession) { session in
                if let ask {
                    OrbitAskTakeoverView(
                        session: session, controller: ask.takeover, ask: ask, browser: browser,
                        spaceAccess: spaceAccess
                    ) {
                        ask.dismiss(session)
                        if model.presentation.modal == .live(session.id) { model.send(.dismissModal) }
                    }
                    .tint(accentColor.tintColor)
                    .environment(\.ohmAccent, accentColor.tintColor ?? .accentColor)
                    .statusBarHidden()
                    .persistentSystemOverlays(.hidden)
                }
            }
            .onChange(of: ask?.liveSession?.id, initial: true) { syncLiveSession() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { syncLiveSession() } }
            .onChange(of: model.presentation.modal, initial: true) { _, modal in
                if modal == .sheet(.agents) { routeAgentsSheet() }
            }
    }

    // MARK: - Actions - Live Session

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }

    private var liveSession: Binding<AskLiveSession?> {
        let shownID: UUID? = if case .live(let id)? = model.presentation.modal { id } else { nil }
        return Binding(
            get: {
                guard case .live(let id)? = model.presentation.modal,
                    let session = ask?.liveSession, session.id == id
                else { return nil }
                return session
            },
            set: {
                guard $0 == nil, let shownID, model.presentation.modal == .live(shownID) else { return }
                if let session = ask?.liveSession, session.id == shownID { ask?.dismiss(session) }
                model.send(.dismissModal)
            }
        )
    }

    /// Synchronizes `model.presentation.modal` with the active live session claimed by this window.
    private func syncLiveSession() {
        guard let ask, let session = ask.liveSession else {
            if case .live? = model.presentation.modal { model.send(.dismissModal) }
            return
        }
        ask.takeover.claim(session, for: browser.windowID, isInFront: scenePhase == .active)
        if ask.takeover.isShowing(session, in: browser.windowID) {
            if model.presentation.modal != .live(session.id) { model.send(.present(.live(session.id))) }
        } else if model.presentation.modal == .live(session.id) {
            model.send(.dismissModal)
        }
    }

    private func routeAgentsSheet() {
        model.send(.dismissed(.agents))
        guard OhmAIFeatures.shared.isEnabled, model.presentation.layer != .switcher(.agents) else { return }
        model.send(.openSwitcher(.agents))
    }

    // MARK: - Actions - Sheets

    @ViewBuilder
    private func sheetContent(for sheet: BrowserPresentation.Sheet) -> some View {
        let dismiss = { model.send(.dismissed(sheet)) }
        switch sheet {
        case .settings(let section):
            OrbitSettingsView(
                browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter, initialSection: section,
                onDismiss: dismiss
            )
            .presentationSizing(.page)
        case .agents:
            Color.clear.onAppear(perform: routeAgentsSheet)
        case .downloads:
            if let space = browser.shownSpace {
                MobileDownloadsView(
                    browser: browser, pages: pages, assignment: BrowserSpaceRuntimeAssignment(space: space),
                    spaceAccess: spaceAccess)
            }
        case .history:
            OrbitMobileLibrarySheet(
                title: "History", prompt: "Search History", notices: pages.notices,
                isLocked: model.selectedSpaceIsLocked, dismiss: dismiss
            ) {
                OrbitMobileHistoryList(model: model, query: $0)
            }
        case .archive:
            OrbitMobileLibrarySheet(
                title: "Archive", prompt: "Search Archive", notices: pages.notices,
                isLocked: model.selectedSpaceIsLocked, dismiss: dismiss
            ) {
                OrbitMobileArchiveList(model: model, query: $0)
            }
        case .adBlocker:
            OrbitMobileAdBlockerSheet(model: model, dismiss: dismiss)
                .presentationDetents([.medium, .large])
        case .customizeToolbar:
            OrbitIPadToolbarSheet(model: model, arrangement: .shared, dismiss: dismiss)
        case .problemReport(let draft):
            OrbitProblemReportSheet(draft: draft) { model.open($0.absoluteString, inNewTab: true) }
                .presentationDetents([.medium, .large])
        }
    }
}

private struct OrbitMobileShellObservers: ViewModifier {
    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    @Binding var windowWidth: CGFloat
    @Binding var keyboardOverlap: CGFloat

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }

    func body(content: Content) -> some View {
        content
            .onChange(
                of: model.hasPreparedBrowser
                    && (browser.shownTab?.surface.showsPage == true || model.presentation.isComposing),
                initial: true
            ) { _, wantsRules in
                guard wantsRules else { return }
                Task { await model.prepareContentBlockingIfNeeded() }
            }
            .onChange(of: ohm.map(ObjectIdentifier.init), initial: true) {
                model.ohm = ohm
                model.openRequestedChat()
            }
            .onChange(of: model.selection, initial: true) { model.followSelection() }
            .onChange(of: OhmAIFeatures.shared.isEnabled) { model.followSelection() }
            .onChange(of: model.presentation.layer) { model.overview.followPresentation() }
            .onChange(of: model.presentation.stage == .locked) { model.overview.followPresentation() }
            .onChange(of: model.lockedSpaceIDs, initial: true) { _, locked in
                model.tabPictures.forget(spaces: locked)
                model.followSelection()
            }
            .onChange(of: model.selectedSpaceIsLocked) { _, isLocked in
                if isLocked, let notice = pages.notices.shown { pages.notices.dismiss(notice) }
            }
            .onChange(of: model.selectedPage?.find.isPresented == true) { _, isPresented in
                model.send(.findChanged(isPresented: isPresented))
            }
            .modifier(OrbitMobileChatObservers(model: model))
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                model.overview.cancelForSceneDeactivation()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .inactive {
                    model.overview.cancelForSceneDeactivation()
                }
                if phase == .background {
                    model.overview.cancelForSceneDeactivation()
                    model.tabPictures.dropDecoded()
                    model.send(.sceneChanged)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) {
                _ in
                model.tabPictures.dropDecoded()
                if model.overview.phase == .closed { model.overview.grid?.clearSnapshot() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) {
                notification in
                let animation = Self.keyboardAnimation(from: notification, reduceMotion: reduceMotion)
                withAnimation(animation) {
                    if let next = keyboardOverlap(from: notification), keyboardOverlap != next {
                        keyboardOverlap = next
                    }
                    model.send(.keyboardChanged(isShown: true))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) {
                notification in
                let animation = Self.keyboardAnimation(from: notification, reduceMotion: reduceMotion)
                withAnimation(animation) {
                    if keyboardOverlap != 0 { keyboardOverlap = 0 }
                    model.send(.keyboardChanged(isShown: false))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                notification in
                guard let next = keyboardOverlap(from: notification), keyboardOverlap != next else { return }
                let animation = Self.keyboardAnimation(from: notification, reduceMotion: reduceMotion)
                withAnimation(animation) { keyboardOverlap = next }
            }
            .onChange(of: transientBrowsing.orphanedPeeks(in: browser), initial: true) {
                transientBrowsing.reconcilePeeks(in: browser)
            }
            .onChange(of: transientBrowsing.peekRequests, initial: true) {
                pages.retainPeekPages(for: transientBrowsing.peekRequests)
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { size in
                if windowWidth != size.width { windowWidth = size.width }
                if size.width > 0 { model.send(.sceneChanged) }
            }
    }

    private func keyboardOverlap(from notification: Notification) -> CGFloat? {
        guard
            let endFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
            let window = model.overview.hostView?.window
                ?? model.barField?.window
                ?? UIApplication.shared.ohmKeyWindow
        else { return nil }
        let converted: CGRect
        if let screen = window.windowScene?.screen {
            converted = window.convert(endFrame, from: screen.coordinateSpace)
        } else {
            converted = window.convert(endFrame, from: nil)
        }
        let overlap = max(0, window.bounds.maxY - converted.minY)
        // Ignore floating or undocked keyboards that don't cover the bottom edge.
        return converted.maxY >= window.bounds.maxY - 2 ? overlap : 0
    }

    private static func keyboardAnimation(from notification: Notification, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        let userInfo = notification.userInfo
        let duration = (userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        guard duration > 0 else { return nil }
        let rawCurve = (userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue
        switch rawCurve.flatMap(UIView.AnimationCurve.init(rawValue:)) {
        case .easeIn: return .easeIn(duration: duration)
        case .easeOut: return .easeOut(duration: duration)
        case .linear: return .linear(duration: duration)
        case .easeInOut: return .easeInOut(duration: duration)
        case .none: return .easeOut(duration: duration)
        @unknown default: return .spring(duration: duration, bounce: 0)
        }
    }
}

/// Follows Ask's chats, which change with every word of a reply, apart from
/// everything else the window follows.
private struct OrbitMobileChatObservers: ViewModifier {
    let model: MobileBrowserRootModel

    func body(content: Content) -> some View {
        content
            .onChange(of: model.askStore != nil && model.presentation.threadID != nil && model.shownChat == nil) {
                model.reconcileChat()
            }
            .onChange(of: model.requestedChat, initial: true) { model.openRequestedChat() }
            .onChange(of: model.movedChat?.id) { if let chat = model.movedChat { model.goTo(.chat(chat.id)) } }
    }
}

struct OrbitMobileNoticeToastView: View {
    let notice: BrowserNotice
    @Environment(\.ohmAccent) private var ohmAccent

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.systemImage)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
            Text(verbatim: notice.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .accessibilityLabel(notice.accessibilityLabel ?? notice.message)
            if let action = notice.action {
                Button(action.title, action: action.perform)
                    .font(.system(size: 12.5, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(ohmAccent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: notice.action == nil ? .combine : .contain)
    }
}
