import AppKit
import SwiftUI

// MARK: - Live Web Pane (Direct BrowserPlatformWebView + Floating Find Pill)

struct OrbitLiveWebPane: View {
    let page: BrowserPage
    let isPageActive: Bool
    let focusRestorationGate: BrowserWebFocusRestorationGate
    let report: (BrowserNotice) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BrowserPlatformWebView(
                page: page,
                isPageActive: isPageActive,
                focusRestorationGate: focusRestorationGate
            )
            .modifier(BrowserPagePermissionPrompts(page: page, report: report))
            .modifier(BrowserPageTranslationHost(translation: page.translation, report: report))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if page.showsFailure {
                OrbitPageFailureView(page: page, report: report)
            }

            VStack(spacing: 0) {
                ForEach(page.engineInfoBars.filter { !page.minimizedInfoBarIDs.contains($0.id) }) { bar in
                    HStack {
                        Text(verbatim: bar.message)
                        Spacer()
                        if !bar.cancelTitle.isEmpty {
                            Button(bar.cancelTitle) { page.answer(bar, with: .cancel) }
                        }
                        if !bar.acceptTitle.isEmpty {
                            Button(bar.acceptTitle) { page.answer(bar, with: .accept) }
                        }
                        if bar.isMinimizable {
                            OrbitButton(systemImage: "minus", accessibilityLabel: "Minimize", size: 22, iconSize: 11) {
                                page.minimizedInfoBarIDs.insert(bar.id)
                            }
                        }
                        if bar.isCloseable {
                            OrbitButton(systemImage: "xmark", accessibilityLabel: "Close", size: 22, iconSize: 11) {
                                page.answer(bar, with: .dismiss)
                            }
                        }
                    }
                    .padding(8)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
            }
            .padding(.top, page.isFindPresented ? 48 : 0)

            if page.isFindPresented {
                OrbitFloatingFindPill(page: page, isPageActive: isPageActive)
                    .padding(8)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .orbitFluidPop(anchor: .topTrailing, dismissBlur: 6)
                    )
                    .zIndex(20)
            }
        }
        .overlay(alignment: .bottomLeading) {
            OrbitLinkHoverOverlay(page: page)
        }
        .animation(
            reduceMotion
                ? nil
                : (page.isFindPresented ? OrbitTokens.findBarAppearSpring : OrbitTokens.findBarDismissSpring),
            value: page.isFindPresented
        )
    }
}

// MARK: - Minimal Floating Find Pill (⌘F, tucked 8 pt from top-right)

private struct OrbitFloatingFindPill: View {
    let page: BrowserPage
    let isPageActive: Bool

    @FocusState private var isFocused: Bool

    private var queryBinding: Binding<String> {
        Binding(
            get: { page.findQuery },
            set: { next in
                guard next != page.findQuery else { return }
                page.find(next, direction: .forward)
            }
        )
    }

    private var matchSummary: Text? {
        if let matches = page.findMatches {
            return Text(verbatim: "\(matches.ordinal.formatted())/\(matches.total.formatted())")
        }
        if let total = page.findUnnumberedTotal {
            let most = WebKitCountingFind.maximumMatches
            return Text(verbatim: total > most ? "\(most.formatted())+" : total.formatted())
        }
        if !page.findQuery.isEmpty, page.findMatchState.readsAsFailure {
            return Text("Not found")
        }
        return nil
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Find in page", text: queryBinding)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .focused($isFocused)
                .frame(width: 150)
                .onSubmit {
                    page.findAgain(.forward)
                }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.intersection([.shift, .command, .option, .control]) == .shift else {
                        return .ignored
                    }
                    page.findAgain(.backward)
                    return .handled
                }

            if let matchSummary {
                matchSummary
                    .fixedSize()
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(
                        page.findMatchState.readsAsFailure
                            ? AnyShapeStyle(OhmStatusTone.danger.color)
                            : AnyShapeStyle(.secondary)
                    )
            }

            HStack(spacing: 2) {
                OrbitButton(
                    systemImage: "chevron.up",
                    accessibilityLabel: "Previous Match",
                    isEnabled: !page.findQuery.isEmpty,
                    size: 22,
                    iconSize: 10.5,
                    action: { page.findAgain(.backward) }
                )
                OrbitButton(
                    systemImage: "chevron.down",
                    accessibilityLabel: "Next Match",
                    isEnabled: !page.findQuery.isEmpty,
                    size: 22,
                    iconSize: 10.5,
                    action: { page.findAgain(.forward) }
                )
                OrbitButton(
                    systemImage: "xmark",
                    accessibilityLabel: "Close Find",
                    size: 22,
                    iconSize: 10,
                    action: { page.dismissFind() }
                )
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 32)
        // Glass alone lets a page's header show through the field.
        .background(.thickMaterial, in: shape)
        .orbitFloatingSurface(in: shape, prominence: .pill)
        .orbitHairlineRim(in: shape)
        .onKeyPress(.escape) {
            page.dismissFind()
            return .handled
        }
        .task(id: "\(page.findFocusRequest)-\(isPageActive)") {
            guard isPageActive, page.findFocusesQueryField else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            let hadFocus = isFocused
            isFocused = true
            // AppKit selects a field's text as it takes the keys, and does nothing for one that has them.
            if hadFocus, let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor {
                editor.selectAll(nil)
            }
        }
        .accessibilityIdentifier("orbit-find-pill")
    }
}

// MARK: - Transient Link Hover Preview Pill

private struct OrbitLinkHoverOverlay: View {
    let page: BrowserPage

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var paneWidth: CGFloat = 0

    private var hoveredLink: (text: String, isExpanded: Bool)? {
        guard !page.isPickingElement,
            let hover = page.linkHover,
            let text = hover.destination?.text,
            !text.isEmpty
        else { return nil }
        return (text, hover.isExpanded)
    }

    var body: some View {
        let link = hoveredLink
        let maxWidth: CGFloat? =
            paneWidth > 0
            ? max(0, min(paneWidth - 16, paneWidth * (link?.isExpanded == true ? 0.90 : 0.60)))
            : nil
        ZStack(alignment: .bottomLeading) {
            if let link {
                let shape = RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                Text(verbatim: link.text)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.thickMaterial, in: shape)
                    .orbitFloatingSurface(in: shape, prominence: .pill)
                    .frame(maxWidth: maxWidth, alignment: .leading)
                    .padding(8)
                    .transition(.opacity)
                    .accessibilityIdentifier("orbit-link-hover-pill")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            if abs(paneWidth - width) > 0.5 { paneWidth = width }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(reduceMotion ? nil : OrbitTokens.hoverFade, value: link != nil)
        .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: link?.isExpanded ?? false)
    }
}

// MARK: - Orbit Peek Overlay (72% × 78% floating card with Liquid Glass header)

struct OrbitPeekOverlayView: View {
    // MARK: - Static Variables

    private static let headerHeight: CGFloat = 44
    private static let pillHeight: CGFloat = 28
    private static let compactWidthThreshold: CGFloat = 560

    // MARK: - Variables

    let request: BrowserPeekRequest
    let model: BrowserRootModel
    let coordinator: BrowserTransientBrowsingCoordinator
    var allowsExpandShortcut: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var peekModel: BrowserPeekModel

    private var peekCard: RoundedRectangle {
        RoundedRectangle(cornerRadius: OrbitTokens.floatCornerRadius, style: .continuous)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? BrowserStartPageCard.ground : Color(nsColor: .windowBackgroundColor)
    }

    private var bareDomain: String {
        let url = peekModel.page?.live.displayURL ?? peekModel.page?.live.pendingNavigationURL ?? request.url
        if let host = url.host(), !host.isEmpty {
            return OrbitPaletteNavigationItem.stripWWW(host)
        }
        return url.scheme?.lowercased() == "about" ? url.absoluteString : ""
    }

    // MARK: - Initializers

    init(
        request: BrowserPeekRequest,
        model: BrowserRootModel,
        coordinator: BrowserTransientBrowsingCoordinator,
        allowsExpandShortcut: Bool = true
    ) {
        self.request = request
        self.model = model
        self.coordinator = coordinator
        self.allowsExpandShortcut = allowsExpandShortcut
        _peekModel = State(
            initialValue: BrowserPeekModel(
                request: request,
                browser: model.browser,
                pages: model.pages,
                spaceAccess: model.spaceAccess,
                coordinator: coordinator
            )
        )
    }

    // MARK: - Body

    var body: some View {
        GeometryReader { proxy in
            let cardWidth = max(proxy.size.width * 0.72, min(360, proxy.size.width - 108))
            let cardHeight = proxy.size.height * 0.78

            ZStack {
                // Undimmed page behind; clicking outside the card dismisses Peek.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { dismissPeek() }
                    .accessibilityHidden(true)

                // Centered 72% × 78% floating Peek card with slim Liquid Glass header.
                VStack(spacing: 0) {
                    peekHeader(cardWidth: cardWidth)

                    ZStack {
                        if let page = peekModel.page {
                            OrbitLiveWebPane(
                                page: page,
                                isPageActive: true,
                                focusRestorationGate: BrowserWebFocusRestorationGate(
                                    browserChromeOwnsFocus: model.chromeOwnsFocus,
                                    pageChromeOwnsFocus: page.isFindPresented || page.showsFailure
                                ),
                                report: model.chrome.showNotice
                            )
                        } else {
                            cardBackground
                                .overlay {
                                    OrbitQuietProgressRing(size: 20)
                                }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: cardWidth, height: cardHeight)
                .clipShape(peekCard)
                .overlay {
                    peekCard
                        .strokeBorder(cardBorderGradient, lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .background {
                    peekCard.fill(cardBackground)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.54 : 0.22), radius: 54, y: 20)
                        .shadow(color: .black.opacity(colorScheme == .dark ? 0.40 : 0.14), radius: 16, y: 6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .orbitKeyMonitor(
            isActive: allowsExpandShortcut,
            keyCodes: [36, 76],
            modifiers: [.command],
            shouldHandle: { !(NSApp.keyWindow?.firstResponder is NSTextView) },
            perform: expandToTab
        )
        .task(id: request.id) {
            _ = peekModel.preparePage(isActive: scenePhase == .active)
        }
        .onDisappear {
            peekModel.releaseForDisappearance()
        }
    }

    // MARK: - Actions - Subviews

    private var cardBorderGradient: LinearGradient {
        if colorScheme == .dark {
            return LinearGradient(
                colors: [Color.white.opacity(0.16), Color.white.opacity(0.06)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [Color.white.opacity(0.70), Color.black.opacity(0.12)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var headerBackground: some View {
        Group {
            if reduceTransparency {
                colorScheme == .dark ? BrowserStartPageCard.surface : Color(nsColor: .windowBackgroundColor)
            } else if #available(macOS 26.0, *) {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay {
                        colorScheme == .dark
                            ? BrowserStartPageCard.ground.opacity(0.50)
                            : Color.white.opacity(0.28)
                    }
            } else {
                OrbitVisualEffectRepresentable(material: .headerView, blendingMode: .withinWindow)
                    .overlay {
                        colorScheme == .dark
                            ? BrowserStartPageCard.surface.opacity(0.72)
                            : Color.white.opacity(0.20)
                    }
            }
        }
    }

    private func peekHeader(cardWidth: CGFloat) -> some View {
        let isCompact = cardWidth < Self.compactWidthThreshold
        return ZStack {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                peekActionPill(isCompact: isCompact)
            }

            peekDomainPill(maxTextWidth: max(60, cardWidth - (isCompact ? 316 : 476)))
        }
        .padding(.horizontal, 10)
        .frame(height: Self.headerHeight)
        .background { headerBackground }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor).opacity(colorScheme == .dark ? 0.55 : 0.45))
                .frame(height: 0.5)
        }
        .overlay(alignment: .bottom) {
            BrowserLoadingBar(page: peekModel.page)
                .frame(height: 1.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-peek-header")
    }

    /// Centered glass pill holding Back, Forward, bare domain (tap copies clean link), and Reload/Stop.
    private func peekDomainPill(maxTextWidth: CGFloat) -> some View {
        let page = peekModel.page
        let canGoBack = page?.live.canGoBack == true
        let canGoForward = page?.live.canGoForward == true
        let isLoading = page?.live.isLoading == true
        let canCopy = page?.linkToCopy != nil

        return HStack(spacing: 2) {
            OrbitButton(
                systemImage: "chevron.left",
                accessibilityLabel: "Back",
                isEnabled: canGoBack,
                size: 22,
                iconSize: 10.5,
                action: { page?.goBack() }
            )
            OrbitButton(
                systemImage: "chevron.right",
                accessibilityLabel: "Forward",
                isEnabled: canGoForward,
                size: 22,
                iconSize: 10.5,
                action: { page?.goForward() }
            )

            Button {
                guard let page, page.copyPageLink() else { return }
                model.chrome.showNotice(.urlCopied)
            } label: {
                Text(verbatim: bareDomain.isEmpty ? String(localized: "Loading…") : bareDomain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: maxTextWidth)
                    .frame(height: 22)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canCopy)
            .help("Copy Link")
            .accessibilityIdentifier("orbit-peek-domain")

            OrbitButton(
                systemImage: isLoading ? "xmark" : "arrow.clockwise",
                accessibilityLabel: isLoading ? "Stop Loading" : "Reload",
                isEnabled: page != nil,
                size: 22,
                iconSize: 10,
                action: {
                    guard let page else { return }
                    if page.live.isLoading {
                        page.stopLoading()
                    } else {
                        page.reload()
                    }
                }
            )
        }
        .padding(.horizontal, 5)
        .frame(height: Self.pillHeight)
        .modifier(OrbitPeekGlassCapsule(isInteractive: false))
    }

    /// Trailing glass action pill with Open as Tab, Open in Split, and Close controls.
    private func peekActionPill(isCompact: Bool) -> some View {
        HStack(spacing: 2) {
            Button(action: expandToTab) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .semibold))
                    if !isCompact {
                        Text("Open as Tab")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, isCompact ? 6 : 9)
                .frame(height: 22)
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.95, cornerRadius: 11, showsHoverFill: true))
            .accessibilityLabel("Open as Tab")
            .help("Open as Tab")
            .accessibilityIdentifier("orbit-peek-open-as-tab")

            OrbitButton(
                systemImage: "rectangle.split.2x1",
                accessibilityLabel: "Open in Split",
                size: 22,
                iconSize: 10.5,
                action: openInSplit
            )

            Rectangle()
                .fill(Color(nsColor: .separatorColor).opacity(0.6))
                .frame(width: 0.5, height: 14)
                .padding(.horizontal, 1)

            OrbitButton(
                systemImage: "xmark",
                accessibilityLabel: "Close Peek",
                size: 22,
                iconSize: 10,
                action: dismissPeek
            )
        }
        .padding(.horizontal, 4)
        .frame(height: Self.pillHeight)
        .modifier(OrbitPeekGlassCapsule(isInteractive: true))
    }

    // MARK: - Actions - Lifecycle

    private func dismissPeek() {
        peekModel.dismiss()
    }

    private func expandToTab() {
        _ = peekModel.promote(to: request.assignment)
    }

    /// Keeps the live page as a tab, then puts that tab beside the one the Peek lay over.
    private func openInSplit() {
        let (browser, assignment) = (model.browser, request.assignment)
        guard let source = browser.shownTab?.id, browser.canOpenLinkInSplit(joining: source, matching: assignment)
        else { return expandToTab() }
        guard peekModel.promote(to: assignment), let kept = browser.shownTab?.id else { return }
        let item = BrowserTabDragItem(tabID: kept, spaceID: assignment.spaceID, profileID: assignment.profileID)
        if browser.addTabToSplit(item, joining: source, at: nil) { model.pages.select() }
    }
}

private struct OrbitPeekGlassCapsule: ViewModifier {
    let isInteractive: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = Capsule()
        if reduceTransparency {
            content
                .background {
                    shape.fill(
                        colorScheme == .dark ? BrowserStartPageCard.surface : Color(nsColor: .controlBackgroundColor))
                }
                .overlay {
                    shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.5)
                }
        } else if #available(macOS 26.0, *) {
            content
                .orbitGlassSurface(in: shape, interactive: isInteractive)
        } else {
            content
                .background {
                    OrbitVisualEffectRepresentable(material: .popover, blendingMode: .withinWindow)
                        .overlay {
                            colorScheme == .dark
                                ? BrowserStartPageCard.surface.opacity(0.58)
                                : Color.white.opacity(0.45)
                        }
                        .clipShape(shape)
                }
                .overlay {
                    shape.strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                        lineWidth: 0.5
                    )
                }
        }
    }
}

// MARK: - Minimal Failure & Locked Space Cards

private struct OrbitPageFailureView: View {
    let page: BrowserPage

    let report: (BrowserNotice) -> Void

    /// The window the page is in. A Quick Window has none, and offers no report.
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?

    private var copyLink: (() -> Void)? {
        guard page.linkToCopy != nil else { return nil }
        return { if page.copyPageLink() { report(.urlCopied) } }
    }

    private var reportProblem: (() -> Void)? {
        model.map { model in
            {
                model.commandActions(windows: nil, layoutDirection: .leftToRight).reportProblem(failedPage: page)
            }
        }
    }

    var body: some View {
        if let message = page.webContentFailureMessage {
            OrbitPageFailureCardView(
                title: page.live.displayURL?.host() ?? String(localized: "Page Couldn’t Load"),
                symbol: "exclamationmark.triangle",
                message: message,
                onRetry: { page.retryAfterProcessFailure() },
                onGoBack: page.live.canGoBack ? { page.goBack() } : nil, onCopyLink: copyLink,
                onReportProblem: reportProblem
            )
        } else if let failure = page.live.failure {
            OrbitPageFailureCardView(
                failure: failure,
                onRetry: { page.retryAfterNavigationFailure() },
                onGoBack: page.canReturnFromNavigationFailure ? { page.returnFromNavigationFailure() } : nil,
                onVisit: page.visitUnverifiedSite, onCopyLink: copyLink, onReportProblem: reportProblem
            )
        }
    }
}

struct OrbitLockedSpaceCard: View {
    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    var allowsDefaultAction: Bool = true
    let onUnlocked: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(space.settings.name, systemImage: "lock.fill")
        } actions: {
            SpaceUnlockButton(space: space, access: spaceAccess, onUnlocked: onUnlocked)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(allowsDefaultAction ? .defaultAction : nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color(nsColor: .windowBackgroundColor)
        }
    }
}
