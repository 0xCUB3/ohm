import AppKit
import SwiftUI

// MARK: - Live Web Pane (Direct BrowserPlatformWebView + Floating Find Pill)

struct OrbitLiveWebPane: View {
    let page: BrowserPage
    let isPageActive: Bool
    let focusRestorationGate: BrowserWebFocusRestorationGate

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BrowserPlatformWebView(
                page: page,
                isPageActive: isPageActive,
                focusRestorationGate: focusRestorationGate
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if page.showsFailure {
                OrbitPageFailureView(page: page)
            }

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

    private var matchSummary: String? {
        if let matches = page.findMatches {
            return "\(matches.ordinal)/\(matches.total)"
        }
        if !page.findQuery.isEmpty, page.findMatchState.readsAsFailure {
            return "0/0"
        }
        return nil
    }

    var body: some View {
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
                Text(verbatim: matchSummary)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(
                        page.findMatchState.readsAsFailure
                            ? AnyShapeStyle(.red)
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
        .orbitFloatingSurface(in: RoundedRectangle(cornerRadius: 10, style: .continuous), prominence: .pill)
        .onKeyPress(.escape) {
            page.dismissFind()
            return .handled
        }
        .task(id: "\(page.findFocusRequest)-\(isPageActive)") {
            guard isPageActive, page.findFocusesQueryField else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            isFocused = true
        }
        .accessibilityIdentifier("orbit-find-pill")
    }
}

// MARK: - Orbit Peek Overlay (72% × 78% calm floating card + 3 floating circular glass buttons)

struct OrbitPeekOverlayView: View {
    let request: BrowserPeekRequest
    let model: BrowserRootModel
    let coordinator: BrowserTransientBrowsingCoordinator
    var allowsExpandShortcut: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var peekModel: BrowserPeekModel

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

                HStack(alignment: .top, spacing: 10) {
                    // Centered 72% × 78% floating Peek card (`floatCornerRadius`, continuous).
                    ZStack {
                        if let page = peekModel.page {
                            OrbitLiveWebPane(
                                page: page,
                                isPageActive: true,
                                focusRestorationGate: BrowserWebFocusRestorationGate(
                                    browserChromeOwnsFocus: model.chromeOwnsFocus,
                                    pageChromeOwnsFocus: page.isFindPresented || page.showsFailure
                                )
                            )
                        } else {
                            Color(nsColor: .windowBackgroundColor)
                                .overlay {
                                    OrbitQuietProgressRing(size: 20)
                                }
                        }
                    }
                    .frame(width: cardWidth, height: cardHeight)
                    .clipShape(peekCard)
                    .overlay {
                        peekCard
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                    }
                    .background {
                        OrbitCardShadow(shape: peekCard, reach: 140) {
                            peekCard.fill(Color(nsColor: .windowBackgroundColor))
                                .orbitElevatedShadow(colorScheme: colorScheme, prominence: .commandBar)
                        }
                    }

                    // 3 floating circular glass buttons flanking outside top-right: ×, ⤢, ▯
                    VStack(spacing: 8) {
                        OrbitCircularGlassButton(
                            systemImage: "xmark",
                            accessibilityLabel: "Close Peek",
                            action: dismissPeek
                        )
                        OrbitCircularGlassButton(
                            systemImage: "arrow.up.left.and.arrow.down.right",
                            accessibilityLabel: "Expand to Tab",
                            action: expandToTab
                        )
                        OrbitCircularGlassButton(
                            systemImage: "rectangle.split.2x1",
                            accessibilityLabel: "Open in Split",
                            action: openInSplit
                        )
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .orbitKeyMonitor(
            isActive: allowsExpandShortcut,
            keyCode: 36,
            modifiers: [.command],
            shouldHandle: { !(NSApp.keyWindow?.firstResponder is NSTextView) },
            perform: expandToTab
        )
        .orbitKeyMonitor(
            isActive: allowsExpandShortcut,
            keyCode: 76,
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

    private var peekCard: RoundedRectangle {
        RoundedRectangle(cornerRadius: OrbitTokens.floatCornerRadius, style: .continuous)
    }

    private func dismissPeek() {
        peekModel.dismiss()
    }

    private func expandToTab() {
        _ = peekModel.promote(to: request.assignment)
    }

    private func openInSplit() {
        let targetURL = peekModel.page?.live.documentURL ?? request.url
        if let sourceTabID = model.browser.shownTab?.id,
            model.browser.openLinkInSplit(url: targetURL, joining: sourceTabID, matching: request.assignment) != nil
        {
            model.pages.select()
            peekModel.dismiss()
        } else {
            expandToTab()
        }
    }
}

// MARK: - Minimal Failure & Locked Space Cards

private struct OrbitPageFailureView: View {
    let page: BrowserPage

    var body: some View {
        if let message = page.webContentFailureMessage {
            OrbitPageFailureCardView(
                title: page.live.displayURL?.host() ?? String(localized: "Page Couldn’t Load"),
                symbol: "exclamationmark.triangle",
                message: message,
                onRetry: { page.retryAfterProcessFailure() }
            )
        } else if let failure = page.live.failure {
            OrbitPageFailureCardView(
                failure: failure,
                onRetry: { page.retryAfterNavigationFailure() },
                onGoBack: page.canReturnFromNavigationFailure ? { page.returnFromNavigationFailure() } : nil
            )
        } else {
            OrbitPageFailureCardView(
                title: page.live.displayURL?.host() ?? String(localized: "Page Couldn’t Load"),
                symbol: "wifi.exclamationmark",
                message: nil,
                onRetry: { page.performReload(.standard) }
            )
        }
    }
}

struct OrbitLockedSpaceCard: View {
    let space: SpaceModel
    let spaceAccess: BrowserSpaceAccessController
    var allowsDefaultAction: Bool = true
    let onUnlocked: () -> Void

    @State private var isUnlocking = false

    var body: some View {
        ContentUnavailableView {
            Label(space.settings.name, systemImage: "lock.fill")
        } actions: {
            Button(isUnlocking ? "Unlocking…" : "Unlock Space") {
                guard !isUnlocking else { return }
                isUnlocking = true
                Task { @MainActor in
                    let unlocked = await spaceAccess.unlock(space)
                    isUnlocking = false
                    if unlocked { onUnlocked() }
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(allowsDefaultAction ? .defaultAction : nil)
            .disabled(isUnlocking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color(nsColor: .controlBackgroundColor).opacity(0.45)
        }
    }
}

// MARK: - Concentric 9 pt Card Styling (Zero Heavy Border)

extension View {
    func orbitWebCardStyle(showsFocusRim: Bool = false) -> some View {
        let card = RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
        return clipShape(card)
            .overlay {
                if showsFocusRim {
                    card
                        .strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .background {
                OrbitCardShadow(shape: card, reach: 12) {
                    card.fill(Color(nsColor: .windowBackgroundColor))
                        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                }
            }
    }
}

/// The shadow a card holding a live page casts, drawn from a still copy of the
/// card's shape behind it. A `.shadow` on the card itself traces the page's own
/// pixels, so Core Animation renders the whole page again offscreen on every
/// frame the page draws. The copy draws once, and only its shadow outside the
/// card shows, so a page that leaves its overscroll clear still shows what lies
/// behind the card. The caster takes the window's background, which its sliver
/// under the card's anti-aliased rim then blends like what lay there before.
private struct OrbitCardShadow<CardShape: Shape, Caster: View>: View {
    let shape: CardShape
    /// How far past the card the shadow reaches: its radius and offset, with room to spare.
    let reach: CGFloat
    @ViewBuilder let caster: Caster

    var body: some View {
        caster
            .mask {
                OrbitCardSurround(shape: shape, reach: reach)
                    .fill(style: FillStyle(eoFill: true))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Everything within `reach` of a card except the card itself.
private struct OrbitCardSurround<CardShape: Shape>: Shape {
    let shape: CardShape
    let reach: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -reach, dy: -reach))
        path.addPath(shape.path(in: rect))
        return path
    }
}
