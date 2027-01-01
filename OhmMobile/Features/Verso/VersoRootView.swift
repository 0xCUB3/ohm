import SwiftUI
import UIKit

/// One window of Ohm on iPhone and iPad. Its model's stage says what it shows: one thing at a time where it is narrow, and
/// the book with its agents beside the page where it is wide. The page stays mounted under all of it.
struct VersoRootView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let dataDeleter: any BrowserSpaceDataDeleting
    let transientBrowsing: BrowserTransientBrowsingCoordinator

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var privateBrowsing: MobilePrivateBrowsingSwitch
    @State private var windowWidth: CGFloat = 0
    @State private var keyboardOverlap: CGFloat = 0

    /// WebKit returns the web view to the host it left. Keep that layout mounted across size class changes until the page
    /// leaves element fullscreen.
    private var isCompact: Bool {
        if model.selectedPage?.isInElementFullscreen == true { return !model.isWide }
        return horizontalSizeClass != .regular
    }

    // MARK: - Initializers

    init(
        model: MobileBrowserRootModel, dataDeleter: any BrowserSpaceDataDeleting,
        transientBrowsing: BrowserTransientBrowsingCoordinator, togglePrivateBrowsing: @escaping () -> Void,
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
        ZStack {
            VersoPageLayer(
                model: model, transientBrowsing: transientBrowsing, isCompact: isCompact,
                privateBrowsing: privateBrowsing)
            stage
            VersoFieldLayer(
                model: model, isCompact: isCompact, windowWidth: windowWidth, keyboardOverlap: keyboardOverlap,
                privateBrowsing: privateBrowsing)
            VersoNotices(model: model)
        }
        .focusedSceneValue(
            \.mobileBrowserCommandContext,
            MobileBrowserCommandContext(
                model: model, transientBrowsing: transientBrowsing, layoutDirection: layoutDirection,
                toggleSidebar: { if !isCompact { model.toggleSidebar() } },
                togglePrivateBrowsing: privateBrowsing.toggle, openInPrivateBrowsing: privateBrowsing.open)
        )
        .modifier(VersoSheets(model: model, dataDeleter: dataDeleter))
        .environment(\.liveSessionWindowID, model.browser.windowID)
        .onChange(of: isCompact, initial: true) { _, isCompact in model.isWide = !isCompact }
        .onChange(of: model.stage.after(.follow, in: model)) { model.go(.follow) }
        .modifier(
            MobileDownloadRiskConfirmationModifier(
                confirmation: model.pages.downloadRiskConfirmation,
                profileIDs: Set(model.browser.spaceModels.map(\.profileID)))
        )
        .modifier(MobileBrowserRootLifecycleModifier(model: model))
        .modifier(
            VersoWindowObservers(
                model: model, transientBrowsing: transientBrowsing, windowWidth: $windowWidth,
                keyboardOverlap: $keyboardOverlap))
    }

    // MARK: - Actions - Stage

    /// What lies over the page. The book has room for all but a Mac's screen on its own leaves.
    @ViewBuilder private var stage: some View {
        if isCompact, model.isAtAgents {
            // Stands while agents turn into a run and back, so no page shows through between them.
            OrbitMobileAskConversation.ground.ignoresSafeArea()
                .transition(.opacity.animation(OrbitMobileTokens.contentMotion))
        }
        switch model.stage {
        case .web: EmptyView()
        case .tabs: if isCompact { VersoTabsView(model: model, privateBrowsing: privateBrowsing) }
        case .agents: if isCompact { VersoAgentsView(model: model).transition(Self.turn) }
        case .chat(let run): if isCompact { VersoChatView(model: model, run: run).transition(Self.turn) }
        case .drive(let run): VersoDriveView(model: model, run: run).transition(Self.turn)
        }
    }

    private static var turn: AnyTransition {
        .asymmetric(insertion: .opacity.animation(OrbitMobileTokens.contentMotion), removal: .identity)
    }
}

/// The browser itself. It reads the presentation, which changes with every letter typed, and hands on only the parts that
/// show, so typing makes nothing under the field again.
private struct VersoPageLayer: View {
    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let isCompact: Bool
    let privateBrowsing: MobilePrivateBrowsingSwitch

    var body: some View {
        let isComposing = model.presentation.isComposing
        Group {
            if isCompact {
                VersoWebView(model: model, transientBrowsing: transientBrowsing, privateBrowsing: privateBrowsing)
            } else {
                VersoBook(
                    model: model, transientBrowsing: transientBrowsing, isComposing: isComposing,
                    privateBrowsing: privateBrowsing)
            }
        }
        .accessibilityHidden(isComposing && isCompact)
        // On iPad the toolbar and its tabs keep working around the field.
        .allowsHitTesting(!isComposing || !isCompact)
    }
}

/// The address field, the bar that picks what to hide on a page, and what the window has to say.
private struct VersoFieldLayer: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let isCompact: Bool
    let windowWidth: CGFloat
    let keyboardOverlap: CGFloat
    let privateBrowsing: MobilePrivateBrowsingSwitch
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // MARK: - Body

    var body: some View {
        let isComposing = model.presentation.isComposing
        ZStack {
            if !model.selectedSpaceIsLocked, !isComposing, model.showsPage,
                let picker = model.pages.activePage?.elementPicker, picker.isActive
            {
                let hasBarBelow = isCompact && verticalSizeClass != .compact
                BrowserElementPickerBar(picker: picker).id(ObjectIdentifier(picker))
                    .padding(.bottom, hasBarBelow ? OrbitMobileTokens.iphoneCapsuleHeight + 18 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            OrbitMobileAddressPresenter(isPresented: isComposing, returnsToBar: model.showsPage) { isOpen in
                OrbitMobileAddressView(
                    model: model, isOpen: isOpen, isCompact: isCompact, windowWidth: windowWidth,
                    keyboardOverlap: keyboardOverlap, toggleLayout: isCompact ? nil : { model.toggleSidebar() },
                    togglePrivateBrowsing: privateBrowsing.toggle)
            }
            OrbitMobileNoticeToasts(
                notices: model.pages.notices, isLocked: model.selectedSpaceIsLocked,
                inset: isCompact ? 10 : OrbitMobileTokens.ipadTopbarHeight + 8)
        }
    }
}

/// What the window follows of its scene, its keyboard and its pages.
private struct VersoWindowObservers: ViewModifier {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    @Binding var windowWidth: CGFloat
    @Binding var keyboardOverlap: CGFloat
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var wantsRules: Bool {
        model.hasPreparedBrowser
            && (model.browser.shownTab?.surface.showsPage == true || model.presentation.isComposing)
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .onChange(of: wantsRules, initial: true) { _, wantsRules in
                if wantsRules { Task { await model.prepareContentBlockingIfNeeded() } }
            }
            .onChange(of: ohm.map(ObjectIdentifier.init), initial: true) { model.ohm = ohm }
            .onChange(of: model.presentationPlace, initial: true) { model.followSelection() }
            .onChange(of: model.lockedSpaceIDs, initial: true) { _, locked in model.tabPictures.forget(spaces: locked) }
            .onChange(of: model.selectedSpaceIsLocked) { _, isLocked in
                if isLocked, let notice = model.pages.notices.shown { model.pages.notices.dismiss(notice) }
            }
            .onChange(of: model.selectedPage?.find.isPresented == true) { _, isPresented in
                model.send(.findChanged(isPresented: isPresented))
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { reconcileKeyboard() }
                if phase == .background { model.tabPictures.dropDecoded() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) {
                _ in model.tabPictures.dropDecoded()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) {
                if $0.object as? UIWindow === window { reconcileKeyboard() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) {
                followKeyboard($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) {
                followKeyboard($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                followKeyboard($0)
            }
            .onChange(of: transientBrowsing.orphanedPeeks(in: model.browser), initial: true) {
                transientBrowsing.reconcilePeeks(in: model.browser)
            }
            .onChange(of: transientBrowsing.peekRequests, initial: true) {
                model.pages.retainPeekPages(for: transientBrowsing.peekRequests)
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { windowWidth = $0 }
    }

    // MARK: - Actions - Keyboard

    private var window: UIWindow? {
        model.zoom.pageView?.window ?? model.barField?.window ?? UIApplication.shared.ohmKeyWindow
    }

    /// A fullscreen player can take the key window without a matching keyboard hide.
    private func reconcileKeyboard() { if window?.hasDockedKeyboard == false { setKeyboardOverlap(0) } }

    private func followKeyboard(_ notification: Notification) {
        let overlap = window?.keyboardOverlap(from: notification) ?? 0
        withAnimation(reduceMotion ? nil : Animation(keyboard: notification)) { setKeyboardOverlap(overlap) }
    }

    private func setKeyboardOverlap(_ overlap: CGFloat) {
        if keyboardOverlap != overlap { keyboardOverlap = overlap }
        let isShown = overlap > 0
        if model.presentation.isKeyboardShown != isShown { model.send(.keyboardChanged(isShown: isShown)) }
    }
}

extension Animation {
    /// The keyboard's own motion, or nil where it has none.
    fileprivate init?(keyboard notification: Notification) {
        let info = notification.userInfo
        let duration = (info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        guard duration > 0 else { return nil }
        let curve = (info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue
        switch curve.flatMap(UIView.AnimationCurve.init(rawValue:)) {
        case .easeIn: self = .easeIn(duration: duration)
        case .easeOut, .none: self = .easeOut(duration: duration)
        case .linear: self = .linear(duration: duration)
        case .easeInOut: self = .easeInOut(duration: duration)
        @unknown default: self = .spring(duration: duration, bounce: 0)
        }
    }
}
