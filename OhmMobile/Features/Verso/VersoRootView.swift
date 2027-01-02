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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var privateBrowsing: MobilePrivateBrowsingSwitch
    @State private var keyboardOverlap: CGFloat = 0
    @State private var agentsSwipeProgress: CGFloat = 0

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

    private var webCover: CGFloat {
        guard isCompact, model.isAtAgents else { return 0 }
        return max(0, min(1, 1 - agentsSwipeProgress))
    }

    private var slideTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .trailing)
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            VersoPageLayer(
                model: model, transientBrowsing: transientBrowsing, isCompact: isCompact,
                privateBrowsing: privateBrowsing
            )
            .modifier(VersoParallaxUnderlay(cover: webCover))
            stage
            VersoFieldLayer(
                model: model, isCompact: isCompact, keyboardOverlap: keyboardOverlap,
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
                model: model, transientBrowsing: transientBrowsing,
                keyboardOverlap: $keyboardOverlap))
    }

    // MARK: - Actions - Stage

    /// What lies over the page. The book has room for all but a Mac's screen on its own leaves.
    @ViewBuilder private var stage: some View {
        if isCompact {
            if case .tabs = model.stage {
                VersoTabsView(model: model, privateBrowsing: privateBrowsing)
            }
            if model.isAtAgents {
                VersoAgentsDeck(
                    model: model, activeStage: model.stage, showsPageButton: true,
                    deckSwipeProgress: $agentsSwipeProgress
                )
                .transition(slideTransition)
                .zIndex(1)
            }
        }
        if case .drive(let run) = model.stage {
            VersoDriveView(model: model, run: run)
                .transition(slideTransition)
                .zIndex(2)
        }
    }
}

/// Subtle iOS navigation parallax and dim scrim for a layer currently covered by a pushed view.
struct VersoParallaxUnderlay: ViewModifier {
    // MARK: - Static Variables

    private static let parallaxShare: CGFloat = 0.24
    private static let maxScrimOpacity: Double = 0.14

    // MARK: - Variables

    let cover: CGFloat
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0

    // MARK: - Body

    func body(content: Content) -> some View {
        let clamped = max(0, min(1, cover))
        let direction: CGFloat = layoutDirection == .leftToRight ? -1 : 1
        content
            .offset(x: reduceMotion ? 0 : direction * width * Self.parallaxShare * clamped)
            .overlay {
                if clamped > 0 {
                    Color.black.opacity(Self.maxScrimOpacity * Double(clamped))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }
}

/// Layered Agents list and active chat stack shared by compact iPhone and the iPad right leaf. Keeps the Agents list and
/// parent chat alive underneath so pushes, pops, and edge swipes reveal the real destination underneath.
struct VersoAgentsDeck: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let activeStage: VersoStage
    let showsPageButton: Bool
    @Binding var deckSwipeProgress: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chatSwipeProgress: CGFloat = 0
    @State private var isAgentsAtRoot = true

    private var activeRun: UUID? {
        switch activeStage {
        case .chat(let run), .drive(let run): run
        case .web, .tabs, .agents: nil
        }
    }

    /// Up to the active chat and its direct parent so swiping back from a subagent reveals its parent chat.
    private var visibleRuns: [UUID] {
        guard let activeRun else { return [] }
        if let parent = model.parentRunID(of: activeRun), parent != activeRun {
            return [parent, activeRun]
        }
        return [activeRun]
    }

    private var agentsCover: CGFloat {
        guard !visibleRuns.isEmpty else { return 0 }
        return visibleRuns.count == 1 ? max(0, min(1, 1 - chatSwipeProgress)) : 1
    }

    private var slideTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .trailing)
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            VersoAgentsView(model: model, isFront: visibleRuns.isEmpty, isAtRoot: $isAgentsAtRoot)
                .background(OrbitMobileAskConversation.ground.ignoresSafeArea())
                .modifier(VersoParallaxUnderlay(cover: agentsCover))
                .allowsHitTesting(visibleRuns.isEmpty)
                .accessibilityHidden(!visibleRuns.isEmpty)
            ForEach(visibleRuns, id: \.self) { run in
                let isTop = run == activeRun
                VersoChatView(model: model, run: run, showsPageButton: showsPageButton, isFront: isTop)
                    .background(OrbitMobileAskConversation.ground.ignoresSafeArea())
                    .modifier(VersoParallaxUnderlay(cover: isTop ? 0 : max(0, min(1, 1 - chatSwipeProgress))))
                    .modifier(
                        VersoEdgeSwipe(isOn: isTop, progress: isTop ? $chatSwipeProgress : nil) {
                            leaveChat(run)
                        }
                    )
                    .allowsHitTesting(isTop)
                    .accessibilityHidden(!isTop)
                    .transition(slideTransition)
                    .zIndex(isTop ? 2 : 1)
            }
        }
        .modifier(
            VersoEdgeSwipe(
                isOn: showsPageButton && visibleRuns.isEmpty && isAgentsAtRoot,
                progress: showsPageButton ? $deckSwipeProgress : nil
            ) {
                model.go(.back, animated: false)
            }
        )
        .onChange(of: activeRun) { _, _ in
            if chatSwipeProgress != 0 { chatSwipeProgress = 0 }
        }
    }

    // MARK: - Actions

    private func leaveChat(_ run: UUID) {
        if model.stage != .chat(run) { model.go(.chat(run), animated: false) }
        model.go(.back, animated: false)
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
                    model: model, isOpen: isOpen, isCompact: isCompact,
                    keyboardOverlap: keyboardOverlap,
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
