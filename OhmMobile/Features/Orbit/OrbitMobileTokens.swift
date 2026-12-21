import SwiftUI
import UIKit

/// Design tokens, motion presets, and shared page/overlay
/// primitives for Orbit Browser on iPhone and iPad.
enum OrbitMobileTokens {
    // MARK: - iPadOS Geometry

    static let ipadTopbarHeight: CGFloat = 40
    static let ipadSidebarWidth: CGFloat = 260
    static let ipadWebViewCornerRadius: CGFloat = 10.5
    static let ipadTabHeight: CGFloat = 36
    static let ipadTopbarTabMinWidth: CGFloat = 112
    static let ipadFavoriteTileHeight: CGFloat = 42
    static let ipadFavoriteTileRadius: CGFloat = 10
    static let ipadSplitGap: CGFloat = 5
    static let ipadCommandPaletteWidth: CGFloat = 456
    static let ipadCommandPaletteAskWidth: CGFloat = 540
    static let ipadPeekButtonSize: CGFloat = 32
    static let grabberFill = Color.secondary.opacity(0.45)

    // MARK: - iOS Geometry (Native iOS 26 Safari Sizing)

    /// Floating bottom Liquid Glass address/search pill height.
    static let iphoneCapsuleHeight: CGFloat = 48
    /// Compact scroll-tucked bottom pill height.
    static let iphoneTuckedHeight: CGFloat = 32

    // MARK: - Motion

    static let morphSpring = Animation.smooth(duration: 0.28)
    static let microSpring = Animation.snappy(duration: 0.22)
    static let drawerSpring = Animation.smooth(duration: 0.26)
    static let pillSpring = Animation.snappy(duration: 0.24)
    static let paletteSpring = Animation.snappy(duration: 0.28)

    // MARK: - Layout Mode

    enum IPadLayoutMode: String {
        case topbar
        case sidebar

        var toggled: IPadLayoutMode { self == .topbar ? .sidebar : .topbar }
    }

    // MARK: - Tab Filtering & Titles

    @MainActor
    static func isVisibleMobileTab(_ tab: TabStateModel) -> Bool {
        tab.nativeView != .gettingStarted
    }

    @MainActor
    static func isStartSurface(_ tab: TabStateModel) -> Bool {
        tab.surface == .startPage || tab.nativeView == .gettingStarted
    }

    @MainActor
    static func title(
        for tab: TabStateModel,
        ohm: OhmIntelligenceHost?,
        core: OhmKernel,
        lockedSpaceIDs: Set<UUID>
    ) -> String {
        if isStartSurface(tab) {
            return String(localized: "Start Page")
        }
        if tab.nativeView == .ask {
            return ohm?.intelligence?.ask.visibleSelectedThread(
                isSpaceLocked: { lockedSpaceIDs.contains($0) },
                spaceIDForTab: { core.state.spaceID(forTab: $0) }
            )?.title ?? String(localized: "Ask")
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
            bottomOverlayInset > 0 || systemSafeAreaBottom > 0
            ? MobileBrowserPageViewport(
                obscuresSystemSafeAreas: true,
                systemSafeAreaInsets: UIEdgeInsets(top: 0, left: 0, bottom: systemSafeAreaBottom, right: 0),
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

    let tab: TabStateModel?
    let space: SpaceModel?
    let page: MobileBrowserPage?
    let spaceAccess: BrowserSpaceAccessController
    let isPrivateBrowsing: Bool
    let cornerRadius: CGFloat
    var bottomCornerRadius: CGFloat? = nil
    var bottomOverlayInset: CGFloat = 0
    var systemSafeAreaBottom: CGFloat = 0
    var askPageContext: BrowserAskPageContext? = nil
    var onFocusTap: (() -> Void)? = nil
    let onOpenPalette: () -> Void
    let onOpenSettings: () -> Void
    var onOpenDevicesSettings: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var effectiveBottomCornerRadius: CGFloat { bottomCornerRadius ?? cornerRadius }

    private var cardShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: cornerRadius,
            bottomLeadingRadius: effectiveBottomCornerRadius,
            bottomTrailingRadius: effectiveBottomCornerRadius,
            topTrailingRadius: cornerRadius,
            style: .continuous
        )
    }

    // MARK: - Body

    var body: some View {
        ZStack {
            if let space, spaceAccess.isLocked(space) {
                OrbitMobileLockedSpaceView(space: space, spaceAccess: spaceAccess, cornerRadius: cornerRadius)
            } else if let tab {
                if tab.surface == .startPage {
                    focusable { emptyView(onTap: onFocusTap ?? onOpenPalette) }
                } else if tab.surface == .nativeView {
                    focusable { nativeSurface(for: tab) }
                } else {
                    webSurface(for: page)
                }
            } else {
                focusable { emptyView(onTap: onFocusTap ?? onOpenPalette) }
            }
        }
        .clipShape(cardShape)
    }

    // MARK: - Subviews

    private func focusable<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content().simultaneousGesture(TapGesture().onEnded { onFocusTap?() })
    }

    private func emptyView(onTap: @escaping () -> Void) -> some View {
        OrbitMobileEmptyView(
            space: space,
            spaceAccess: spaceAccess,
            cornerRadius: cornerRadius,
            bottomCornerRadius: effectiveBottomCornerRadius,
            onTap: onTap
        )
    }

    @ViewBuilder
    private func nativeSurface(for tab: TabStateModel) -> some View {
        switch tab.nativeView {
        case .ask?:
            OrbitMobileAskView(
                spaceAccess: spaceAccess,
                isPrivateBrowsing: isPrivateBrowsing,
                pageContext: isPrivateBrowsing ? nil : askPageContext,
                bottomOverlayInset: bottomOverlayInset + systemSafeAreaBottom,
                onComposerFocus: onFocusTap,
                onOpenDevicesSettings: onOpenDevicesSettings ?? onOpenSettings
            )
        case .settings?:
            emptyView(onTap: onFocusTap ?? onOpenSettings)
        default:
            emptyView(onTap: onFocusTap ?? onOpenPalette)
        }
    }

    @ViewBuilder
    private func webSurface(for page: MobileBrowserPage?) -> some View {
        if let page {
            if let failure = page.live.failure, page.committedNavigationCount == 0 {
                focusable {
                    OrbitPageFailureCardView(
                        failure: failure,
                        onRetry: { page.retryAfterNavigationFailure() },
                        onGoBack: page.canReturnFromNavigationFailure ? { page.returnFromNavigationFailure() } : nil
                    )
                }
            } else {
                ZStack {
                    Color(uiColor: page.themeColor ?? page.underPageColor ?? .systemBackground)
                    OrbitMobileWebHostRepresentable(
                        page: page,
                        bottomOverlayInset: bottomOverlayInset,
                        systemSafeAreaBottom: systemSafeAreaBottom,
                        onFocusTap: onFocusTap
                    )
                    .id(page.tabID)
                }
            }
        } else {
            focusable { emptyView(onTap: onFocusTap ?? onOpenPalette) }
        }
    }
}

/// Lock placeholder for biometric-protected Spaces.
struct OrbitMobileLockedSpaceView: View {
    // MARK: - Variables

    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    let cornerRadius: CGFloat

    private var isAuthenticating: Bool { spaceAccess.isAuthenticating(space) }

    // MARK: - Body

    var body: some View {
        ZStack {
            OrbitMobileEmptyView(
                space: space,
                spaceAccess: spaceAccess,
                cornerRadius: cornerRadius,
                onTap: unlock
            )
            .opacity(0.35)

            ContentUnavailableView {
                Label(space.settings.name, systemImage: "lock.fill")
            } actions: {
                Button(isAuthenticating ? "Unlocking…" : "Unlock", action: unlock)
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .disabled(isAuthenticating)
            }
        }
    }

    private func unlock() {
        guard !isAuthenticating else { return }
        Task { _ = await spaceAccess.unlock(space) }
    }
}

/// Floating Liquid Glass Find-in-Page pill.
struct OrbitMobileFindPill: View {
    // MARK: - Variables

    let page: MobileBrowserPage
    var isObscuredByOverlay: Bool = false

    @State private var query = ""
    @FocusState private var isFocused: Bool

    // MARK: - Body

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            TextField("Find in page", text: $query)
                .font(.subheadline)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isFocused)
                .onSubmit { page.find(query, direction: .forward) }
                .onChange(of: query) { _, value in
                    if value != page.findQuery { page.find(value, direction: .forward) }
                }
                .frame(minWidth: 120, maxWidth: 190)

            if !query.isEmpty, let label = page.findMatchState.label {
                Text(label)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(
                        page.findMatchState.readsAsFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)
                    )
                    .lineLimit(1)
                    .fixedSize()
            }

            findButton("chevron.up", label: "Previous Match") { page.find(query, direction: .backward) }
            findButton("chevron.down", label: "Next Match") { page.find(query, direction: .forward) }
            findButton("xmark", label: "Close Find") { page.dismissFind() }
                .keyboardShortcut(isObscuredByOverlay ? nil : .cancelAction)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .glassEffect(.regular, in: .capsule)
        .onAppear { query = page.findQuery }
        .onChange(of: page.findQuery) { _, newValue in
            if newValue != query { query = newValue }
        }
        .task(id: page.findFocusRequest) {
            guard page.findFocusesQueryField else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            isFocused = true
        }
    }

    private func findButton(
        _ systemImage: String, label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle().inset(by: -9))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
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
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .shadow(
                                    color: .black.opacity(colorScheme == .dark ? 0.48 : 0.16),
                                    radius: 24, x: 0, y: 12
                                )
                                .offset(y: peekDragOffset * 0.85)
                                .animation(
                                    reduceMotion || peekDragOffset != 0 ? nil : OrbitMobileTokens.paletteSpring,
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
            Color(uiColor: activeLease?.page?.themeColor ?? .systemBackground)
            if let page = activeLease?.page {
                OrbitMobileWebHostRepresentable(page: page).id(page.tabID)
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
