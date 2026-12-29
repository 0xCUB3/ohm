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
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.82), in: shape)
        .orbitFloatingSurface(in: shape, prominence: .pill)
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
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.82), in: shape)
                    .orbitFloatingSurface(in: shape, prominence: .pill)
                    .frame(maxWidth: maxWidth, alignment: .leading)
                    .padding(8)
                    .transition(.opacity)
                    .accessibilityIdentifier("orbit-link-hover-pill")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background {
            if link != nil {
                Color.clear
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: { width in
                        if abs(paneWidth - width) > 0.5 { paneWidth = width }
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(reduceMotion ? nil : OrbitTokens.hoverFade, value: link != nil)
        .animation(reduceMotion ? nil : OrbitTokens.microSpring, value: link?.isExpanded ?? false)
    }
}

// MARK: - Orbit Peek Overlay (72% × 78% floating card under the bar a Mini Window wears)

struct OrbitPeekOverlayView: View {
    // MARK: - Variables

    let request: BrowserPeekRequest
    let model: BrowserRootModel
    let coordinator: BrowserTransientBrowsingCoordinator
    var allowsExpandShortcut: Bool = true

    @Environment(\.scenePhase) private var scenePhase
    @State private var peekModel: BrowserPeekModel

    private var ground: Color { Color(nsColor: .windowBackgroundColor) }

    private var spaceName: String {
        model.browser.spaceModel(matching: request.assignment)?.settings.name ?? ""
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
        let card = RoundedRectangle(cornerRadius: OrbitTokens.windowCornerRadius, style: .continuous)
        GeometryReader { proxy in
            ZStack {
                // Undimmed page behind; clicking outside the card dismisses Peek.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { dismissPeek() }
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    OrbitMiniBar(
                        closing: .button(dismissPeek), page: peekModel.page, address: request.url,
                        spaceName: spaceName, allowsShortcut: allowsExpandShortcut,
                        report: model.chrome.showNotice, open: expandToTab, ask: askAboutPage, split: openInSplit)
                    pageContent.orbitMiniPageCard()
                }
                .clipShape(card)
                .background {
                    card.fill(ground).orbitFloatingSurface(in: card, prominence: .commandBar)
                }
                .frame(
                    width: max(proxy.size.width * 0.72, min(360, proxy.size.width - 108)),
                    height: proxy.size.height * 0.78)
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

    @ViewBuilder
    private var pageContent: some View {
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
            ground.overlay { OrbitQuietProgressRing(size: 20) }
        }
    }

    // MARK: - Actions - Lifecycle

    private func dismissPeek() {
        peekModel.dismiss()
    }

    private func expandToTab() {
        _ = peekModel.promote(to: request.assignment)
    }

    /// Ask reads the tab on show, so the page becomes one first.
    private func askAboutPage() {
        guard peekModel.promote(to: request.assignment) else { return }
        model.chrome.openAsk(attachingPage: true)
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

// MARK: - Minimal Failure & Locked Space Cards

private struct OrbitPageFailureView: View {
    let page: BrowserPage

    let report: (BrowserNotice) -> Void

    /// The window the page is in. A Mini Window has none, and offers no report.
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

    private var switchEngine: (() -> Void)? {
        guard page.corePage.state?.engine == .webKit,
            model?.browser.core.state.engines?.engines.contains(where: { $0.kind == .chromium }) == true
        else {
            return nil
        }
        return { _ = page.corePage.move(to: .chromium) }
    }

    private var fixSite: (() -> Void)? {
        guard model != nil else { return nil }
        return { NotificationCenter.default.post(name: .orbitFixThisSite, object: nil) }
    }

    var body: some View {
        if let message = page.webContentFailureMessage {
            OrbitPageFailureCardView(
                title: page.live.displayURL?.host() ?? String(localized: "Page Couldn’t Load"),
                symbol: "exclamationmark.triangle",
                message: message,
                onRetry: { page.retryAfterProcessFailure() },
                onGoBack: page.live.canGoBack ? { page.goBack() } : nil, onCopyLink: copyLink,
                onReportProblem: reportProblem,
                onSwitchEngine: switchEngine,
                onFixSite: fixSite
            )
        } else if let failure = page.live.failure {
            OrbitPageFailureCardView(
                failure: failure,
                onRetry: { page.retryAfterNavigationFailure() },
                onGoBack: page.canReturnFromNavigationFailure ? { page.returnFromNavigationFailure() } : nil,
                onVisit: page.visitUnverifiedSite, onCopyLink: copyLink, onReportProblem: reportProblem,
                onSwitchEngine: switchEngine,
                onFixSite: fixSite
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
