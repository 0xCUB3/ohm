import SwiftUI
import UIKit

/// Design tokens, motion presets, and shared page/overlay
/// primitives for Orbit Browser on iPhone and iPad.
enum OrbitMobileTokens {
    // MARK: - iPadOS Geometry

    static let ipadTopbarHeight: CGFloat = 40
    static let ipadWebViewCornerRadius: CGFloat = 10.5
    /// Safari's address field and the width it keeps in the middle of the bar.
    static let ipadFieldHeight: CGFloat = 44
    static let ipadFieldWidth: CGFloat = 360
    /// The room the toolbar's buttons keep at either side of it.
    static let ipadBarButtonsWidth: CGFloat = 224
    /// One tab, and the track the tabs share, with the space under it.
    static let ipadTabHeight: CGFloat = 32
    static let ipadTabTrackHeight: CGFloat = 36
    static let ipadTabStripHeight: CGFloat = 46
    static let ipadTopbarTabMinWidth: CGFloat = 120
    static let ipadFavoriteTileHeight: CGFloat = 42
    static let ipadFavoriteTileRadius: CGFloat = 10
    static let ipadSplitGap: CGFloat = 5
    static let ipadPeekButtonSize: CGFloat = 32
    static let grabberFill = Color.secondary.opacity(0.45)

    // MARK: - iOS Geometry (Native iOS 26 Safari Sizing)

    /// Floating bottom Liquid Glass address/search pill height.
    static let iphoneCapsuleHeight: CGFloat = 48
    /// Compact scroll-tucked bottom pill height.
    static let iphoneTuckedHeight: CGFloat = 32
    /// How far the tucked pill sits below where the bar rests.
    static let iphoneTuckedDrop: CGFloat = 20
    /// The bar along the top of a phone on its side.
    static let landscapeBarHeight: CGFloat = 64
    static let landscapeFieldWidth: CGFloat = 318
    /// Back, the address and Tabs together.
    static let iphoneBarWidth: CGFloat = 334

    /// The largest text a bar of a fixed height has room for.
    static let barTextLimit = ...DynamicTypeSize.xxxLarge

    // MARK: - Colors

    /// The ground the tabs lie on, and a card on it: the system's in light, and
    /// in dark the core's warm cinder and charcoal rather than black.
    static let canvas = UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 24 / 255, green: 22 / 255, blue: 18 / 255, alpha: 1) : .systemGroupedBackground
    }
    static let cardSurface = UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 40 / 255, green: 37 / 255, blue: 31 / 255, alpha: 1) : .secondarySystemGroupedBackground
    }

    // MARK: - Motion

    /// A whole page moving: into its card and back, or aside for the next.
    static let pageMotion = Animation.spring(response: 0.34, dampingFraction: 0.88)
    /// Tabs, bars and panes, at the pace the Mac's tabs move.
    static let tabMotion = Animation.smooth(duration: 0.28)
    /// A small part of a control changing in place.
    static let contentMotion = Animation.smooth(duration: 0.2)
    static let entranceScale = CGFloat(DesignMotion.entranceScale)

    // MARK: - Moving Pages

    /// The corners a page takes on as soon as it leaves the screen's edges.
    static let pageCornerRadius: CGFloat = 52
    static let wideCornerRadius: CGFloat = 18
    static let cardCornerRadius: CGFloat = 21
    /// Safari iOS 27 card face aspect ratios (width / height).
    static let cardUprightAspect: CGFloat = 0.71
    static let cardLandscapeAspect: CGFloat = 1.55
    static let cardWideAspect: CGFloat = 0.77
    /// The space between two pages sliding past each other.
    static let pageGap: CGFloat = 42
    /// How soft the tabs are behind a page the finger still has.
    static let revealBlur: CGFloat = 14

    // MARK: - Tab Filtering & Titles

    @MainActor
    static func isVisibleMobileTab(_ tab: TabStateModel) -> Bool {
        tab.nativeView != .gettingStarted
    }

    @MainActor
    static func isStartSurface(_ tab: TabStateModel) -> Bool {
        tab.surface == .startPage || tab.nativeView == .gettingStarted
    }

    /// What `tab` is called. Only an Ask tab reads `chat`, which changes with every word of a reply.
    @MainActor
    static func title(
        for tab: TabStateModel,
        chat: @autoclosure () -> BrowserAskThread?
    ) -> String {
        if isStartSurface(tab) {
            return String(localized: "Start Page")
        }
        if tab.nativeView == .ask {
            return chat()?.title ?? String(localized: "Ask")
        }
        if tab.nativeView == .settings {
            return String(localized: "Settings")
        }
        if !tab.displayTitle.isEmpty {
            return tab.displayTitle
        }
        return displayHost(for: tab.url.flatMap(URL.init(string:))) ?? String(localized: "New Tab")
    }

    static func displayHost(for url: URL?) -> String? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

typealias OrbitMobileTabFavicon = OrbitTabFaviconView

/// SwiftUI wrapper hosting a `MobileBrowserPage`'s `WKWebView` inside `MobileBrowserWebHostView`.
struct OrbitMobileWebHostRepresentable: UIViewRepresentable {
    // MARK: - Variables

    let page: MobileBrowserPage
    var bottomOverlayInset: CGFloat = 0
    var systemSafeAreaTop: CGFloat = 0
    var systemSafeAreaBottom: CGFloat = 0
    var onFocusTap: (() -> Void)? = nil

    // MARK: - Actions

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MobileBrowserWebHostView {
        let host = MobileBrowserWebHostView()
        update(host, coordinator: context.coordinator)
        return host
    }

    func updateUIView(_ host: MobileBrowserWebHostView, context: Context) {
        update(host, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ host: MobileBrowserWebHostView, coordinator: Coordinator) {
        host.detach(stopsLoading: false)
    }

    private func update(_ host: MobileBrowserWebHostView, coordinator: Coordinator) {
        let viewport: MobileBrowserPageViewport =
            bottomOverlayInset > 0 || systemSafeAreaBottom > 0 || systemSafeAreaTop > 0
            ? MobileBrowserPageViewport(
                obscuresSystemSafeAreas: true,
                systemSafeAreaInsets: UIEdgeInsets(
                    top: systemSafeAreaTop, left: 0, bottom: systemSafeAreaBottom, right: 0),
                bottomChromeHeight: bottomOverlayInset
            )
            : .inline
        host.configureViewport(viewport)
        host.attach(page.webView)
        coordinator.onFocusTap = onFocusTap
        if onFocusTap != nil, coordinator.tapRecognizer.view == nil {
            host.addGestureRecognizer(coordinator.tapRecognizer)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onFocusTap: (() -> Void)?

        lazy var tapRecognizer: UITapGestureRecognizer = {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            recognizer.cancelsTouchesInView = false
            recognizer.delaysTouchesBegan = false
            recognizer.delegate = self
            return recognizer
        }()

        @objc private func handleTap() { onFocusTap?() }

        nonisolated func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }
    }
}

/// Content stage rendering live WebView, Ask, Settings, navigation failure,
/// locked Space, or the `OrbitMobileEmptyView` start page.
struct OrbitMobilePageCardView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let tab: TabStateModel?
    let page: MobileBrowserPage?
    var cornerRadius: CGFloat = 0
    var bottomOverlayInset: CGFloat = 0
    var systemSafeAreaTop: CGFloat = 0
    var systemSafeAreaBottom: CGFloat = 0
    var onFocusTap: (() -> Void)? = nil

    // MARK: - Body

    var body: some View {
        ZStack {
            if let space = model.browser.shownSpace, model.selectedSpaceIsLocked {
                OrbitMobileLockedSpaceView(space: space, spaceAccess: model.spaceAccess)
            } else if tab?.surface == .webPage, let page {
                webSurface(for: page)
            } else {
                Group {
                    switch tab?.nativeView {
                    case .ask?:
                        OrbitMobileAskView(
                            model: model, bottomOverlayInset: bottomOverlayInset + systemSafeAreaBottom,
                            onComposerFocus: onFocusTap)
                    case .settings?: OrbitMobileEmptyView(model: model, onTap: onFocusTap ?? { model.openSettings() })
                    default: OrbitMobileEmptyView(model: model, onTap: onFocusTap ?? model.editAddress)
                    }
                }
                // It keeps a list's rows from being tapped, so it is there only for a pane to focus.
                .simultaneousGesture(focusTap, including: onFocusTap == nil ? .subviews : .all)
            }
        }
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }

    // MARK: - Subviews

    private var focusTap: some Gesture { TapGesture().onEnded { onFocusTap?() } }

    @ViewBuilder
    private func webSurface(for page: MobileBrowserPage) -> some View {
        if let failure = page.live.failure, page.committedNavigationCount == 0 {
            OrbitPageFailureCardView(
                failure: failure,
                onRetry: { page.retryAfterNavigationFailure() },
                onGoBack: page.canReturnFromNavigationFailure ? { page.returnFromNavigationFailure() } : nil,
                onVisit: page.visitUnverifiedSite
            )
            .simultaneousGesture(focusTap)
        } else {
            ZStack {
                Color(uiColor: page.underPageColor ?? .systemBackground)
                OrbitMobileWebHostRepresentable(
                    page: page,
                    bottomOverlayInset: bottomOverlayInset,
                    systemSafeAreaTop: systemSafeAreaTop,
                    systemSafeAreaBottom: systemSafeAreaBottom,
                    onFocusTap: onFocusTap
                )
                .modifier(BrowserSitePermissionHost(page: page))
                .modifier(BrowserPageTranslationHost(translation: page.translation) { model.pages.notices.show($0) })
                .id(page.tabID)
            }
        }
    }
}

/// Lock placeholder for biometric-protected Spaces.
struct OrbitMobileLockedSpaceView: View {
    // MARK: - Variables

    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController

    // MARK: - Body

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
                .onTapGesture { Task { await spaceAccess.unlock(space) } }
                .opacity(0.35)

            ContentUnavailableView {
                Label(space.settings.name, systemImage: "lock.fill")
            } actions: {
                SpaceUnlockButton(space: space, access: spaceAccess)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
            }
        }
    }
}

/// Circular Liquid Glass icon button shared by Peek and Command Palette actions.
struct OrbitMobileCircleIconButton: View {
    // MARK: - Variables

    let systemImage: String
    let label: String
    let action: () -> Void

    // MARK: - Body

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .frame(
                    width: OrbitMobileTokens.ipadPeekButtonSize - 8,
                    height: OrbitMobileTokens.ipadPeekButtonSize - 8
                )
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(Text(label))
    }
}

/// Modal Peek overlay with centered rounded card and floating circular glass controls.
struct OrbitMobilePeekOverlay: View {
    // MARK: - Variables

    let browser: BrowserStore
    let pages: MobileBrowserPageStore
    let coordinator: BrowserTransientBrowsingCoordinator
    let spaceAccess: BrowserSpaceAccessController
    let supportsSplit: Bool
    let onPromoted: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeLease: MobileBrowserTransientPageLease?
    @GestureState private var peekDragOffset: CGFloat = 0
    @State private var dismissHapticCount = 0
    @State private var promoteHapticCount = 0

    private var activeRequest: BrowserPeekRequest? {
        coordinator.peekRequests.last { $0.isSelected(in: browser) }
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            if let request = activeRequest,
                let space = browser.spaceModel(matching: request.assignment),
                !spaceAccess.isLocked(space)
            {
                let progress = min(1, max(0, peekDragOffset / 240))
                ZStack {
                    Color.black.opacity(0.32 * (1 - progress * 0.6))
                        .ignoresSafeArea()
                        .onTapGesture {
                            dismissHapticCount += 1
                            coordinator.dismissPeek(request)
                        }

                    GeometryReader { proxy in
                        let isCompact = proxy.size.width < 600
                        let cardWidth = isCompact ? proxy.size.width - 24 : min(proxy.size.width * 0.85, 920)
                        let cardHeight = isCompact ? proxy.size.height * 0.82 : proxy.size.height * 0.88

                        HStack(alignment: .top, spacing: 10) {
                            peekCard(request: request, space: space)
                                .frame(width: cardWidth, height: cardHeight)
                                .clipShape(.rect(cornerRadius: 12, style: .continuous))
                                // A shape's shadow needs no look at the page that moves with it.
                                .background {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(uiColor: .systemBackground))
                                        .shadow(
                                            color: .black.opacity(colorScheme == .dark ? 0.48 : 0.16),
                                            radius: 24, x: 0, y: 12)
                                }
                                .offset(y: peekDragOffset * 0.85)
                                .animation(
                                    reduceMotion || peekDragOffset != 0 ? nil : OrbitMobileTokens.tabMotion,
                                    value: peekDragOffset
                                )

                            if !isCompact {
                                GlassEffectContainer(spacing: 8) {
                                    VStack(spacing: 8) {
                                        closePeekButton(request: request)
                                        OrbitMobileCircleIconButton(
                                            systemImage: "arrow.up.left.and.arrow.down.right",
                                            label: "Expand to Tab"
                                        ) {
                                            promoteHapticCount += 1
                                            expandToTab(request: request, space: space)
                                        }
                                        if supportsSplit {
                                            OrbitMobileCircleIconButton(
                                                systemImage: "rectangle.split.2x1",
                                                label: "Open in Split"
                                            ) {
                                                openInSplit(request: request, space: space)
                                            }
                                        }
                                    }
                                }
                                .padding(.top, 4)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if isCompact {
                                GlassEffectContainer(spacing: 8) {
                                    HStack(spacing: 8) {
                                        OrbitMobileCircleIconButton(
                                            systemImage: "arrow.up.left.and.arrow.down.right",
                                            label: "Open as Tab"
                                        ) {
                                            promoteHapticCount += 1
                                            expandToTab(request: request, space: space)
                                        }
                                        closePeekButton(request: request)
                                    }
                                }
                                .padding(10)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale))))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
                .task(id: request.id) { prepareLease(for: request, in: space) }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: dismissHapticCount)
        .sensoryFeedback(.selection, trigger: promoteHapticCount)
    }

    // MARK: - Helpers

    private func peekCard(request: BrowserPeekRequest, space: SpaceModel) -> some View {
        ZStack {
            Color(uiColor: activeLease?.page?.underPageColor ?? .systemBackground)
            if let page = activeLease?.page {
                OrbitMobileWebHostRepresentable(page: page)
                    .modifier(BrowserSitePermissionHost(page: page))
                    .id(page.tabID)
            } else {
                ProgressView()
            }
        }
        .overlay(alignment: .top) {
            Capsule()
                .fill(OrbitMobileTokens.grabberFill)
                .frame(width: 36, height: 5)
                .frame(width: 60, height: 28)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .updating($peekDragOffset) { value, state, _ in
                            guard abs(value.translation.height) > abs(value.translation.width) * 1.2 else { return }
                            state = value.translation.height
                        }
                        .onEnded { value in
                            guard abs(value.translation.height) > abs(value.translation.width) * 1.2 else { return }
                            let dy = value.translation.height
                            let vy = value.velocity.height
                            if dy > 80 || vy > 600 {
                                dismissHapticCount += 1
                                coordinator.dismissPeek(request)
                            } else if dy < -72 || vy < -600 {
                                promoteHapticCount += 1
                                expandToTab(request: request, space: space)
                            }
                        }
                )
                .accessibilityHidden(true)
        }
    }

    private func closePeekButton(request: BrowserPeekRequest) -> some View {
        OrbitMobileCircleIconButton(systemImage: "xmark", label: "Close Peek") {
            dismissHapticCount += 1
            coordinator.dismissPeek(request)
        }
        .keyboardShortcut(.cancelAction)
    }

    private func prepareLease(for request: BrowserPeekRequest, in space: SpaceModel) {
        activeLease = pages.host.peekPageLease(for: request) {
            pages.makeTransientPageLease(
                url: request.url,
                in: space,
                presentation: .peek,
                engineNavigation: nil,
                opener: request.sourceTabID,
                onUserActivity: {},
                onDownloadOnlyNavigation: nil
            )
        }
    }

    private func expandToTab(request: BrowserPeekRequest, space: SpaceModel) {
        let targetURL = activeLease?.page?.live.displayURL ?? request.url
        coordinator.dismissPeek(request)
        _ = browser.openNewTab(url: targetURL, in: space.id)
        pages.select()
        onPromoted()
    }

    private func openInSplit(request: BrowserPeekRequest, space: SpaceModel) {
        let targetURL = activeLease?.page?.live.displayURL ?? request.url
        let sourceTabID = browser.shownTab?.id ?? request.sourceTabID
        coordinator.dismissPeek(request)
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        if browser.openLinkInSplit(url: targetURL, joining: sourceTabID, matching: assignment) == nil {
            _ = browser.openNewTab(url: targetURL, in: space.id)
        }
        pages.select()
        onPromoted()
    }
}
