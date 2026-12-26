import SwiftUI
import UIKit

/// Design tokens, motion presets, and shared page/overlay primitives for Orbit Browser on iPhone and iPad.
enum OrbitMobileTokens {
    // MARK: - iPadOS Geometry

    static let ipadTopbarHeight: CGFloat = 40
    static let ipadWebViewCornerRadius: CGFloat = 10.5
    static let ipadFieldHeight: CGFloat = 44
    static let ipadFieldWidth: CGFloat = 360
    static let ipadBarButtonsWidth: CGFloat = 224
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

    static let iphoneCapsuleHeight: CGFloat = 48
    static let iphoneTuckedHeight: CGFloat = 32
    static let iphoneTuckedDrop: CGFloat = 20
    static let landscapeBarHeight: CGFloat = 64
    static let landscapeFieldWidth: CGFloat = 318
    static let iphoneBarWidth: CGFloat = 362
    static let barTextLimit = ...DynamicTypeSize.xxxLarge

    // MARK: - Colors

    private static let darkCardSurface = UIColor(red: 40 / 255, green: 37 / 255, blue: 31 / 255, alpha: 1)
    private static let darkGlassTint = Color(red: 0.08, green: 0.08, blue: 0.09).opacity(0.55)
    static let canvas: UIColor = .systemGroupedBackground
    static let cardSurface = UIColor {
        $0.userInterfaceStyle == .dark ? darkCardSurface : .secondarySystemGroupedBackground
    }

    /// Readable Liquid Glass style for chrome floating over webpages.
    static func barGlass(for colorScheme: ColorScheme, interactive: Bool = true) -> Glass {
        let base: Glass = colorScheme == .dark ? .regular.tint(darkGlassTint) : .regular
        return interactive ? base.interactive() : base
    }

    // MARK: - Motion

    static let pageMotion = OhmMotion.morph
    static let tabMotion = OhmMotion.tabs
    static let contentMotion = OhmMotion.hoverFade
    static let entranceScale = OhmMotion.entranceScale

    // MARK: - Moving Pages

    static let pageCornerRadius: CGFloat = 52
    static let wideCornerRadius: CGFloat = 18
    static let cardCornerRadius: CGFloat = 21
    static let cardUprightAspect: CGFloat = 0.71
    static let cardLandscapeAspect: CGFloat = 1.55
    static let cardWideAspect: CGFloat = 0.77
    static let cardWideLandscapeAspect: CGFloat = 1.38
    static let pageGap: CGFloat = 42
    static let revealBlur: CGFloat = 14

    // MARK: - Tab Filtering & Titles

    @MainActor static func isVisibleMobileTab(_ tab: TabStateModel) -> Bool { tab.nativeView != .gettingStarted }
    @MainActor static func isStartSurface(_ tab: TabStateModel) -> Bool {
        tab.surface == .startPage || tab.nativeView == .gettingStarted
    }

    /// Reads `chat` only for Ask tabs so unrelated tabs skip streaming observation updates.
    @MainActor static func title(for tab: TabStateModel, chat: @autoclosure () -> BrowserAskThread?) -> String {
        if isStartSurface(tab) { return String(localized: "Start Page") }
        if tab.nativeView == .ask { return chat()?.title ?? String(localized: "Agents") }
        if tab.nativeView == .settings { return String(localized: "Settings") }
        if !tab.displayTitle.isEmpty { return tab.displayTitle }
        return displayHost(for: tab.url.flatMap(URL.init(string:))) ?? String(localized: "New Tab")
    }

    static func displayHost(for url: URL?) -> String? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

typealias OrbitMobileTabFavicon = OrbitTabFaviconView

extension EnvironmentValues {
    /// Whether the tab overview or the address field covers the page.
    @Entry var orbitPageIsCovered = false
}

struct OrbitMobileWebHostRepresentable: UIViewRepresentable {
    // MARK: - Variables

    let page: MobileBrowserPage
    var bottomOverlayInset: CGFloat = 0
    var systemSafeAreaTop: CGFloat = 0
    var systemSafeAreaBottom: CGFloat = 0
    var onFocusTap: (() -> Void)? = nil
    @Environment(\.orbitPageIsCovered) private var isCovered

    // MARK: - Actions

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> MobileBrowserWebHostView {
        let host = MobileBrowserWebHostView()
        update(host, coordinator: context.coordinator)
        return host
    }
    func updateUIView(_ view: MobileBrowserWebHostView, context: Context) {
        update(view, coordinator: context.coordinator)
    }
    static func dismantleUIView(_ host: MobileBrowserWebHostView, coordinator: Coordinator) {
        host.detach(stopsLoading: false)
    }

    private func update(_ host: MobileBrowserWebHostView, coordinator: Coordinator) {
        let hasInsets = bottomOverlayInset > 0 || systemSafeAreaBottom > 0 || systemSafeAreaTop > 0
        let insets = UIEdgeInsets(top: systemSafeAreaTop, left: 0, bottom: systemSafeAreaBottom, right: 0)
        host.configureViewport(
            hasInsets
                ? .init(
                    obscuresSystemSafeAreas: true, systemSafeAreaInsets: insets,
                    bottomChromeHeight: bottomOverlayInset)
                : .inline)
        host.attach(page.webView)
        // The page's content comes from WebKit's own process, which SwiftUI's
        // modifiers and the host's flags don't reach. Only the web view's do.
        page.webView.accessibilityElementsHidden = isCovered
        page.webView.isUserInteractionEnabled = !isCovered
        coordinator.onFocusTap = onFocusTap
        if onFocusTap != nil, coordinator.tapRecognizer.view == nil {
            host.addGestureRecognizer(coordinator.tapRecognizer)
        }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    case .ask? where OhmAIFeatures.shared.isEnabled:
                        OrbitMobileAskView(
                            model: model, bottomOverlayInset: bottomOverlayInset + systemSafeAreaBottom,
                            onComposerFocus: onFocusTap
                        )
                        .transition(.opacity)
                    case .settings?:
                        OrbitMobileEmptyView(
                            model: model, bottomOverlayInset: bottomOverlayInset + systemSafeAreaBottom,
                            onTap: onFocusTap ?? { model.openSettings() })
                    default:
                        OrbitMobileEmptyView(
                            model: model, bottomOverlayInset: bottomOverlayInset + systemSafeAreaBottom,
                            onTap: onFocusTap ?? model.editAddress)
                    }
                }
                .simultaneousGesture(focusTap, including: onFocusTap == nil ? .subviews : .all)
            }
        }
        .animation(
            OhmMotion.resolved(OrbitMobileTokens.contentMotion, reduceMotion: reduceMotion),
            value: tab?.nativeView == .ask && OhmAIFeatures.shared.isEnabled
        )
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }

    // MARK: - Subviews

    private var focusTap: some Gesture { TapGesture().onEnded { onFocusTap?() } }

    @ViewBuilder private func webSurface(for page: MobileBrowserPage) -> some View {
        if let failure = page.live.failure {
            OrbitPageFailureCardView(
                failure: failure, onRetry: { page.retryAfterNavigationFailure() },
                onGoBack: page.canReturnFromNavigationFailure ? { page.returnFromNavigationFailure() } : nil,
                onVisit: page.visitUnverifiedSite, onReportProblem: { model.reportProblem(failedPage: page) }
            )
            .simultaneousGesture(focusTap)
        } else {
            ZStack {
                Color(uiColor: page.underPageColor ?? .systemBackground)
                OrbitMobileWebHostRepresentable(
                    page: page, bottomOverlayInset: bottomOverlayInset,
                    systemSafeAreaTop: systemSafeAreaTop, systemSafeAreaBottom: systemSafeAreaBottom,
                    onFocusTap: onFocusTap
                )
                .modifier(BrowserSitePermissionHost(page: page))
                .modifier(BrowserPageTranslationHost(translation: page.translation) { model.pages.notices.show($0) })
                .id(page.tabID)
            }
        }
    }
}

struct OrbitMobileLockedSpaceView: View {
    // MARK: - Variables

    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController

    // MARK: - Body

    var body: some View {
        ZStack {
            Color(uiColor: OrbitMobileTokens.canvas).ignoresSafeArea()
            ContentUnavailableView {
                Label(space.settings.name, systemImage: "lock.fill")
            } actions: {
                SpaceUnlockButton(space: space, access: spaceAccess)
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
            }
        }
    }
}

struct OrbitMobileCircleIconButton: View {
    // MARK: - Variables

    let systemImage: String
    let label: String
    let action: () -> Void

    // MARK: - Body

    var body: some View {
        let size = OrbitMobileTokens.ipadPeekButtonSize - 8
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: 13, weight: .semibold)).frame(width: size, height: size)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel(Text(label))
    }
}

/// Hugs short content tightly while truncating labels wider than `maxWidth`.
private struct OrbitChipWidthCap: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let offered = min(proposal.width ?? maxWidth, maxWidth)
        return child.sizeThatFits(ProposedViewSize(width: offered, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Liquid Glass capsule shown over a web tab opened or switched from an Ask chat for 1-tap return.
struct OrbitMobileChatReturnChip: View {
    // MARK: - Static Variables

    private static let visualHeight: CGFloat = 36
    private static let tapHeight: CGFloat = 44
    private static let maxChipWidth: CGFloat = 248

    // MARK: - Variables

    let chat: BrowserAskThread
    let onReturn: () -> Void
    let onDismiss: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(OhmMobileAccentColor.storageKey) private var accentColor = OhmMobileAccentColor.ohm
    @State private var hapticCount = 0

    private var namedTitle: String? {
        let trimmed = chat.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == String(localized: "New Chat") ? nil : trimmed
    }

    private var title: String { namedTitle ?? String(localized: "Back to Chat") }

    // MARK: - Body

    var body: some View {
        OrbitChipWidthCap(maxWidth: Self.maxChipWidth) {
            HStack(spacing: 0) {
                Button {
                    hapticCount += 1
                    onReturn()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accentColor.tintColor ?? .accentColor)
                        Text(verbatim: title)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 6)
                    .frame(height: Self.tapHeight)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(namedTitle.map { Text("Back to \($0)") } ?? Text("Back to Chat"))

                Button("Dismiss", systemImage: "xmark") {
                    hapticCount += 1
                    onDismiss()
                }
                .labelStyle(.iconOnly)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: Self.tapHeight)
                .contentShape(.rect)
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }
            .padding(.trailing, 2)
            .frame(height: Self.visualHeight)
            .glassEffect(OrbitMobileTokens.barGlass(for: colorScheme), in: .capsule)
            .frame(minHeight: Self.tapHeight)
        }
        .sensoryFeedback(.selection, trigger: hapticCount)
        .accessibilityElement(children: .contain)
    }
}

/// Liquid Glass capsule shown inside Ask to jump back to the live web tab it came from or is bound to.
struct OrbitMobileWebTabReturnChip: View {
    // MARK: - Static Variables

    private static let maxChipWidth: CGFloat = 220
    private static let tapHeight: CGFloat = 44

    // MARK: - Variables

    let tab: TabStateModel
    let favicons: FaviconAssets
    var minHeight: CGFloat = 36
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hapticCount = 0

    private var title: String {
        if let host = OrbitMobileTokens.displayHost(for: tab.url.flatMap(URL.init(string:))) {
            return host
        }
        let trimmed = tab.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Back to Page") : trimmed
    }

    // MARK: - Body

    var body: some View {
        OrbitChipWidthCap(maxWidth: Self.maxChipWidth) {
            Button {
                hapticCount += 1
                action()
            } label: {
                HStack(spacing: 6) {
                    OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 16, cornerRadius: 4)
                    Text(verbatim: title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: minHeight)
                .glassEffect(OrbitMobileTokens.barGlass(for: colorScheme), in: .capsule)
                .frame(minHeight: max(minHeight, Self.tapHeight))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
        }
        .sensoryFeedback(.selection, trigger: hapticCount)
        .accessibilityLabel(
            OrbitMobileTokens.displayHost(for: tab.url.flatMap(URL.init(string:))) == nil
                && tab.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? Text("Back to Page") : Text("Return to \(title)")
        )
    }
}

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

    private var activeRequest: BrowserPeekRequest? { coordinator.peekRequests.last { $0.isSelected(in: browser) } }

    // MARK: - Body

    var body: some View {
        ZStack {
            if let request = activeRequest, let space = browser.spaceModel(matching: request.assignment),
                !spaceAccess.isLocked(space)
            {
                let progress = min(1, max(0, peekDragOffset / 240))
                ZStack {
                    Color.black.opacity(0.32 * (1 - progress * 0.6)).ignoresSafeArea().onTapGesture { dismiss(request) }
                    GeometryReader { proxy in
                        let isCompact = proxy.size.width < 600
                        let width = isCompact ? proxy.size.width - 24 : min(proxy.size.width * 0.85, 920)
                        let height = proxy.size.height * (isCompact ? 0.82 : 0.88)
                        HStack(alignment: .top, spacing: 10) {
                            peekCard(request: request, space: space).frame(width: width, height: height)
                                .clipShape(.rect(cornerRadius: 12, style: .continuous))
                                .background {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(uiColor: .systemBackground))
                                        .shadow(
                                            color: .black.opacity(colorScheme == .dark ? 0.48 : 0.16),
                                            radius: 24, x: 0, y: 12)
                                }
                                .offset(y: peekDragOffset * 0.85)
                                .animation(
                                    OhmMotion.resolved(
                                        OhmMotion.tabs, reduceMotion: reduceMotion || peekDragOffset != 0),
                                    value: peekDragOffset)
                            if !isCompact {
                                peekControls(request: request, space: space, isCompact: false).padding(.top, 4)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if isCompact { peekControls(request: request, space: space, isCompact: true).padding(10) }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .transition(OhmMotion.inPlaceTransition)
                .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { dismiss(request) }
                .task(id: request.id) { prepareLease(for: request, in: space) }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: dismissHapticCount)
        .sensoryFeedback(.selection, trigger: promoteHapticCount)
    }

    // MARK: - Helpers

    private func peekControls(request: BrowserPeekRequest, space: SpaceModel, isCompact: Bool) -> some View {
        let url = currentURL(for: request)
        let copiedLink = url.map { browser.core.linkToCopy($0) }
        let otherSpaces = browser.availableTabMoveDestinationSpaces(
            from: BrowserSpaceRuntimeAssignment(space: space), accessController: spaceAccess)
        let close = OrbitMobileCircleIconButton(systemImage: "xmark", label: "Close Peek") { dismiss(request) }
            .keyboardShortcut(.cancelAction)
        let expand = OrbitMobileCircleIconButton(
            systemImage: "arrow.up.left.and.arrow.down.right", label: isCompact ? "Open as Tab" : "Expand to Tab"
        ) { promote(request, in: space, split: false, haptic: true) }
        .keyboardShortcut(.return, modifiers: .command)
        let hasLinkActions = url != nil || copiedLink?.url != nil
        return GlassEffectContainer(spacing: 8) {
            if isCompact {
                HStack(spacing: 8) {
                    if hasLinkActions {
                        peekMoreMenu(
                            request: request, space: space, url: url, copiedLink: copiedLink, otherSpaces: otherSpaces)
                    }
                    expand
                    close
                }
            } else {
                VStack(spacing: 8) {
                    close
                    expand
                    if supportsSplit {
                        OrbitMobileCircleIconButton(systemImage: "rectangle.split.2x1", label: "Open in Split") {
                            promote(request, in: space, split: true)
                        }
                    }
                    if hasLinkActions {
                        peekMoreMenu(
                            request: request, space: space, url: url, copiedLink: copiedLink, otherSpaces: otherSpaces)
                    }
                }
            }
        }
    }

    private func peekMoreMenu(
        request: BrowserPeekRequest, space: SpaceModel, url: URL?, copiedLink: BrowserCopiedLink?,
        otherSpaces: [SpaceModel]
    ) -> some View {
        let size = OrbitMobileTokens.ipadPeekButtonSize - 8
        return Menu {
            Group {
                if let url {
                    Button("Open in Background Tab", systemImage: "plus.square.on.square") {
                        openInBackgroundTab(url, request: request, in: space)
                    }
                    if !otherSpaces.isEmpty {
                        Menu("Open in Other Space", systemImage: "square.stack") {
                            ForEach(otherSpaces) { destination in
                                Button(
                                    destination.settings.name,
                                    systemImage: OrbitSpacePicker.symbolName(for: destination, isLocked: false)
                                ) {
                                    openInOtherSpace(destination, url: url, request: request, from: space)
                                }
                            }
                            .labelStyle(.titleAndIcon)
                        }
                    }
                }
                if let copiedLink, let cleanedURL = copiedLink.url {
                    if url != nil { Divider() }
                    Button("Copy Link", systemImage: "doc.on.doc") {
                        if BrowserPageLinkClipboard.copy(copiedLink) { pages.notices.show(.urlCopied) }
                    }
                    Button("Share…", systemImage: "square.and.arrow.up") {
                        MobileBrowserDialogPresenter.present(
                            UIActivityViewController(activityItems: [cleanedURL], applicationActivities: nil))
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).frame(width: size, height: size)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel(Text("More Actions"))
    }

    private func currentURL(for request: BrowserPeekRequest) -> URL? {
        if let documentURL = activeLease?.page?.live.documentURL, ExternalWebLink.accepts(documentURL) {
            return documentURL
        }
        return ExternalWebLink.accepts(request.url) ? request.url : nil
    }

    private func openInBackgroundTab(_ url: URL, request: BrowserPeekRequest, in space: SpaceModel) {
        guard browser.openBackgroundTab(url: url, in: space.id) != nil else { return }
        dismiss(request)
        pages.notices.show(
            BrowserNotice(
                message: String(localized: "Opened in Background Tab"),
                systemImage: "plus.square.on.square"))
    }

    private func openInOtherSpace(
        _ destination: SpaceModel, url: URL, request: BrowserPeekRequest, from space: SpaceModel
    ) {
        let source = BrowserTabRuntimeAssignment(
            tabID: request.sourceTabID, spaceID: space.id, profileID: space.profileID)
        let host = BrowserLinkDestinationHost(browser: browser, spaceAccess: spaceAccess)
        guard host.openLink(url, from: source, in: BrowserSpaceRuntimeAssignment(space: destination)) else { return }
        dismiss(request)
        pages.notices.show(
            BrowserNotice(
                message: String(localized: "Opened in \(destination.settings.name)"),
                systemImage: OrbitSpacePicker.symbolName(for: destination, isLocked: false)))
    }

    private func peekCard(request: BrowserPeekRequest, space: SpaceModel) -> some View {
        ZStack {
            Color(uiColor: activeLease?.page?.underPageColor ?? .systemBackground)
            if let page = activeLease?.page {
                OrbitMobileWebHostRepresentable(page: page).modifier(BrowserSitePermissionHost(page: page))
                    .id(page.tabID)
            } else {
                ProgressView()
            }
        }
        .overlay(alignment: .top) {
            Capsule().fill(OrbitMobileTokens.grabberFill).frame(width: 36, height: 5).frame(width: 60, height: 28)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .updating($peekDragOffset) { value, state, _ in
                            if Self.isVertical(value) { state = value.translation.height }
                        }
                        .onEnded { value in
                            guard Self.isVertical(value) else { return }
                            let (dy, vy) = (value.translation.height, value.velocity.height)
                            if dy > 80 || vy > 600 {
                                dismiss(request)
                            } else if dy < -72 || vy < -600 {
                                promote(request, in: space, split: false, haptic: true)
                            }
                        }
                )
                .accessibilityHidden(true)
        }
    }

    private static func isVertical(_ value: DragGesture.Value) -> Bool {
        abs(value.translation.height) > abs(value.translation.width) * 1.2
    }

    private func dismiss(_ request: BrowserPeekRequest) {
        dismissHapticCount += 1
        coordinator.dismissPeek(request)
    }

    private func prepareLease(for request: BrowserPeekRequest, in space: SpaceModel) {
        activeLease = pages.host.peekPageLease(for: request) {
            pages.makeTransientPageLease(
                url: request.url, in: space, presentation: .peek, engineNavigation: nil,
                opener: request.sourceTabID, onUserActivity: {}, onDownloadOnlyNavigation: nil)
        }
    }

    private func promote(_ request: BrowserPeekRequest, in space: SpaceModel, split: Bool, haptic: Bool = false) {
        if haptic { promoteHapticCount += 1 }
        let sourceTabID = browser.shownTab?.id ?? request.sourceTabID
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let joinsSplit = split && browser.canOpenLinkInSplit(joining: sourceTabID, matching: assignment)
        if keepPage(of: request, matching: assignment) == nil {
            // Memory pressure can take the Peek's page back. The tab then loads the link again.
            _ = browser.openNewTab(url: request.url, in: space.id)
        }
        coordinator.dismissPeek(request)
        if joinsSplit, let kept = browser.shownTab?.id, kept != sourceTabID {
            _ = browser.addTabToSplit(
                .init(tabID: kept, spaceID: assignment.spaceID, profileID: assignment.profileID),
                joining: sourceTabID, at: nil)
        }
        pages.select()
        onPromoted()
    }

    /// Keeps the Peek's page as a tab, with its scroll position and whatever was typed into it.
    private func keepPage(
        of request: BrowserPeekRequest, matching assignment: BrowserSpaceRuntimeAssignment
    ) -> BrowserTransientPagePromotion.Outcome? {
        guard let lease = activeLease, let page = lease.page else { return nil }
        return BrowserTransientPagePromotion(
            page: page.corePage, url: page.live.documentURL ?? request.url, destinationAssignment: assignment
        ).perform(in: browser, isLocked: spaceAccess.isLocked) { tabID, space in
            guard let tab = space.shownTab(tabID),
                let kept = pages.host.adoptTransientPage(
                    lease, as: tabID, in: space, through: browser, prepare: { _ in true })
            else { return false }
            kept.adopt(tabID: tabID, tab: BrowserPageTab(tab, images: browser.core.state.favicons))
            pages.host.retain(kept, for: tabID)
            return true
        }
    }
}
