import SwiftUI
import UIKit

/// Natural thumb-zone Orbit Browser analog for iPhone (`.compact` width).
///
/// Features:
/// - Concentric rounded WebView card extending under the home indicator (`14 pt` top, `32 pt` bottom corners)
/// - Floating bottom Orbit Liquid Glass Capsule (`44 pt` tall, `22 pt` pill radius) hovering `8 pt` above
///   the home indicator directly over live webpage content; swipe horizontally to switch tabs or up for tabs
/// - Native frosted `.sheet` Tab & Space Drawer (`[.medium, .large]` detents, visible grabber)
/// - ZERO permanent URL box, ZERO 5-button Safari clutter bar, ZERO floating AI FAB!
struct OrbitIPhoneShellView: View {
    let model: MobileBrowserRootModel
    let transientBrowsing: BrowserTransientBrowsingCoordinator
    let hasActiveDownloads: Bool
    let isPalettePresented: Bool
    let onOpenPalette: (OrbitCommandPaletteRequest) -> Void
    let onOpenSettings: () -> Void
    let onOpenDevicesSettings: () -> Void
    let onOpenDownloads: () -> Void
    let onTogglePrivateBrowsing: () -> Void
    let onToggleAdBlockerForTab: (TabStateModel, SiteContentBlockingSwitch) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    @State private var isTabDrawerPresented = false
    @State private var scrollObserver = OrbitWebViewScrollObserver()
    @State private var isKeyboardVisible = false
    @State private var bottomSafeAreaInset: CGFloat = 0
    @GestureState private var capsuleDragOffset: CGSize = .zero
    @State private var capsuleHapticCount = 0

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }
    private var palette: OrbitMobilePalette { OrbitMobilePalette(colorScheme: colorScheme) }
    private var activeSpace: SpaceModel? { browser.shownSpace }
    private var isSpaceLocked: Bool { model.selectedSpaceIsLocked }
    private var activePage: MobileBrowserPage? { isSpaceLocked ? nil : model.selectedPage }

    private var hasPeekOverlay: Bool {
        transientBrowsing.peekRequests.contains { $0.isSelected(in: browser) }
    }

    private var activePageURL: URL? {
        guard !isSpaceLocked else { return nil }
        return activePage?.live.displayURL ?? browser.shownTab?.url.flatMap(URL.init(string:))
    }

    private var hidesCapsuleForKeyboard: Bool {
        isKeyboardVisible && !isPalettePresented && !isTabDrawerPresented && activePage?.isFindPresented != true
    }

    private var isCapsuleTucked: Bool {
        scrollObserver.isTucked && activePage != nil && !isTabDrawerPresented
    }

    private var cardBottomOverlayInset: CGFloat {
        if hidesCapsuleForKeyboard { return 0 }
        if activePage?.isFindPresented == true { return 52 }
        return isCapsuleTucked ? 34 : 58
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            OrbitAtmosphericBackdrop(
                space: activeSpace,
                pageColor: activePage?.themeColor ?? activePage?.underPageColor
            )

            // Concentric rounded WebView / Empty State extending under the bottom safe area
            // so the floating Liquid Glass capsule refracts live page content.
            OrbitMobilePageCardView(
                tab: browser.shownTab,
                space: activeSpace,
                page: activePage,
                spaceAccess: spaceAccess,
                isPrivateBrowsing: browser.isPrivateBrowsing,
                cornerRadius: OrbitMobileTokens.iphoneWebViewCornerRadius,
                bottomCornerRadius: OrbitMobileTokens.iphoneWebViewBottomCornerRadius,
                emptyEmblemSize: 74,
                bottomOverlayInset: cardBottomOverlayInset,
                systemSafeAreaBottom: hidesCapsuleForKeyboard ? 0 : bottomSafeAreaInset,
                askPageContext: isSpaceLocked ? nil : model.askPageContext,
                onOpenPalette: {
                    guard !isSpaceLocked else { return }
                    onOpenPalette(.newTab)
                },
                onOpenSettings: onOpenSettings,
                onOpenDevicesSettings: onOpenDevicesSettings
            )
            .padding(OrbitMobileTokens.iphoneBezel)
            .ignoresSafeArea(edges: .bottom)

            // Thumb-reachable Find-in-Page pill anchored at bottom above keyboard / home indicator.
            if !isSpaceLocked, let page = activePage, page.isFindPresented {
                OrbitMobileFindPill(
                    page: page,
                    isObscuredByOverlay: isPalettePresented || isTabDrawerPresented || hasPeekOverlay
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .zIndex(12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Floating bottom Orbit Liquid Glass Capsule (auto-tucks on scroll down).
            if !hidesCapsuleForKeyboard, !isPalettePresented, activePage?.isFindPresented != true {
                Group {
                    if isCapsuleTucked {
                        tuckedCapsulePill
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    } else {
                        liquidGlassCapsule
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .zIndex(10)
            }

            // Peek overlay.
            OrbitMobilePeekOverlay(
                browser: browser,
                pages: pages,
                coordinator: transientBrowsing,
                spaceAccess: spaceAccess,
                supportsSplit: false,
                onPromoted: { model.activateSelectedTab() }
            )
            .zIndex(20)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.safeAreaInsets.bottom
        } action: { bottom in
            bottomSafeAreaInset = bottom
        }
        .animation(reduceMotion ? nil : OrbitMobileTokens.capsuleSpring, value: isCapsuleTucked)
        .sensoryFeedback(.selection, trigger: capsuleHapticCount)
        .onChange(of: activePage?.tabID, initial: true) { _, _ in
            scrollObserver.observe(activePage?.webView)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        .sheet(isPresented: $isTabDrawerPresented) {
            tabDrawerSheetContent
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
        }
    }

    // MARK: - Floating Bottom Orbit Liquid Glass Capsule (44 pt Tall, 22 pt Radius)

    private var liquidGlassCapsule: some View {
        HStack(spacing: 8) {
            // Leading: Tabs / Space pill (Space dot + count).
            Button {
                isTabDrawerPresented = true
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(OrbitAtmosphericBackdrop.spaceTintColor(for: activeSpace, isDark: palette.isDark))
                        .frame(width: 7, height: 7)
                    if openTabCount > 0 {
                        Text("\(openTabCount)")
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(palette.primaryText)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(palette.subtleControlFill, in: Capsule())
                .contentShape(Rectangle().inset(by: -7))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Tabs and Spaces"))

            // Center: clean host/domain — tap for Command Palette, long-press for quick actions.
            Button {
                guard !isSpaceLocked else { return }
                let currentURL = activePage?.live.displayURL?.absoluteString ?? browser.shownTab?.url ?? ""
                if browser.shownTab?.surface == .webPage, !currentURL.isEmpty {
                    onOpenPalette(.editLocation(currentURL))
                } else {
                    onOpenPalette(.newTab)
                }
            } label: {
                HStack(spacing: 5) {
                    if isSpaceLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .accessibilityHidden(true)
                    }
                    Text(capsuleTitle)
                        .font(.system(size: 14, weight: isShowingEmptyState || isSpaceLocked ? .regular : .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(isShowingEmptyState || isSpaceLocked ? palette.secondaryText : palette.primaryText)
                .frame(maxWidth: .infinity)
                .frame(height: OrbitMobileTokens.iphoneCapsuleHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isSpaceLocked)
            .contextMenu { capsuleContextMenu }
            .accessibilityLabel(Text(capsuleTitle))
            .accessibilityHint(isSpaceLocked ? Text("Space is locked") : Text("Opens the command palette"))
            .accessibilityActions {
                if !isSpaceLocked {
                    Button("Previous Tab") {
                        if switchTabBySwipe(direction: -1) {
                            capsuleHapticCount += 1
                        }
                    }
                    Button("Next Tab") {
                        if switchTabBySwipe(direction: 1) {
                            capsuleHapticCount += 1
                        }
                    }
                }
            }

            // Trailing: borderless-safe agent beads (0 px when idle, hidden in Private/locked Spaces) + quiet `+` button.
            if !browser.isPrivateBrowsing, !isSpaceLocked {
                OrbitMobileAgentBeadsPill(ohm: ohm, isBlocked: browser.isPrivateBrowsing || isSpaceLocked) {
                    guard !browser.isPrivateBrowsing, !isSpaceLocked else { return }
                    model.openAskTab()
                }
            }

            Button {
                guard !isSpaceLocked else { return }
                onOpenPalette(.newTab)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(isSpaceLocked ? palette.disabledIcon : palette.primaryText)
                    .frame(width: 32, height: 32)
                    .contentShape(Circle().inset(by: -6))
            }
            .buttonStyle(.plain)
            .disabled(isSpaceLocked)
            .accessibilityLabel(Text("New Tab"))
        }
        .padding(.horizontal, 8)
        .frame(height: OrbitMobileTokens.iphoneCapsuleHeight)
        .overlay(alignment: .bottom) {
            if let page = activePage, page.live.isLoading {
                GeometryReader { proxy in
                    Capsule()
                        .fill(palette.primaryText.opacity(0.45))
                        .frame(width: max(24, proxy.size.width * max(0.08, page.estimatedProgress)), height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 20)
            }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .shadow(color: palette.paletteShadow.opacity(0.65), radius: 14, x: 0, y: 6)
        .offset(reduceMotion ? .zero : capsuleDragOffset)
        .animation(reduceMotion ? nil : OrbitMobileTokens.capsuleSpring, value: capsuleDragOffset)
        .gesture(
            DragGesture(minimumDistance: 14)
                .updating($capsuleDragOffset) { value, state, transaction in
                    transaction.disablesAnimations = true
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) > abs(dy) {
                        state = CGSize(width: max(-36, min(36, dx * 0.45)), height: 0)
                    } else if dy < 0 {
                        state = CGSize(width: 0, height: max(-24, dy * 0.4))
                    } else {
                        state = .zero
                    }
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let pdx = value.predictedEndTranslation.width
                    let pdy = value.predictedEndTranslation.height
                    if abs(dy) > abs(dx), dy < -24 || pdy < -72 {
                        isTabDrawerPresented = true
                        capsuleHapticCount += 1
                    } else if abs(dx) > abs(dy) * 1.2, abs(dx) > 36 || abs(pdx) > 84 {
                        let delta = (abs(pdx) > abs(dx) ? pdx : dx) < 0 ? 1 : -1
                        if switchTabBySwipe(direction: delta) {
                            capsuleHapticCount += 1
                        }
                    }
                }
        )
    }

    @ViewBuilder
    private var capsuleContextMenu: some View {
        if !isSpaceLocked, let tab = browser.shownTab, let space = activeSpace {
            OrbitMobileTabMenu(
                tab: tab,
                space: space,
                browser: browser,
                pages: pages,
                pageURL: activePageURL,
                pageTitle: activePage?.live.title ?? tab.displayTitle,
                isLoading: activePage?.live.isLoading == true,
                onAskAboutPage: activePage != nil ? { onOpenPalette(.ask(attachingPage: true)) } : nil,
                onFindOnPage: activePage.map { page in { page.presentFind() } },
                onReloadOrStop: activePage.map { page in { page.reloadOrStop() } },
                onToggleAdBlocker: { blockingSwitch in onToggleAdBlockerForTab(tab, blockingSwitch) },
                onCloseTab: {
                    _ = browser.closeTab(tab.id)
                    pages.select()
                }
            )
        }
    }

    /// Minimal tucked indicator when reading/scrolling down; tapping reveals the full capsule.
    private var tuckedCapsulePill: some View {
        Button {
            scrollObserver.reveal()
        } label: {
            Text(tuckedHostTitle)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 26)
                .glassEffect(.regular.interactive(), in: .capsule)
                .contentShape(Rectangle().inset(by: -9))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Show navigation bar"))
    }

    // MARK: - Native Frosted Sheet Tab & Space Drawer

    private var tabDrawerSheetContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top row: Space Picker pill.
            HStack(spacing: 8) {
                OrbitSpacePickerButton(
                    browser: browser,
                    spaceAccess: spaceAccess,
                    onSelectSpace: { id in
                        browser.selectSpace(id)
                        pages.select()
                    },
                    onTogglePrivateBrowsing: {
                        isTabDrawerPresented = false
                        onTogglePrivateBrowsing()
                    }
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)

            // Scrollable Favorites + Unboxed 36 pt Tab Rows.
            if let space = activeSpace, !spaceAccess.isLocked(space) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        let pins = space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab)
                        if !pins.isEmpty {
                            OrbitFavoritesGridView(
                                favorites: pins,
                                selectedTabID: browser.shownTab?.id,
                                favicons: browser.core.state.favicons,
                                onSelect: { tabID in
                                    model.selectTab(tabID)
                                    isTabDrawerPresented = false
                                },
                                onUnpin: { id in _ = try? browser.togglePin(id) }
                            )
                        }

                        OrbitUnboxedTabListView(
                            browser: browser,
                            pages: pages,
                            space: space,
                            rowHeight: OrbitMobileTokens.iphoneDrawerTabHeight,
                            supportsSplit: false,
                            onSelectTab: { tabID in
                                model.selectTab(tabID)
                                isTabDrawerPresented = false
                            },
                            onCloseTab: { tabID in
                                _ = browser.closeTab(tabID)
                                pages.select()
                            },
                            onNewTab: {
                                isTabDrawerPresented = false
                                guard !isSpaceLocked else { return }
                                onOpenPalette(.newTab)
                            },
                            onSplitWithTab: { _ in },
                            onAskAboutPage: { tab in
                                guard !isSpaceLocked, !browser.isPrivateBrowsing else { return }
                                model.selectTab(tab.id)
                                isTabDrawerPresented = false
                                onOpenPalette(.ask(attachingPage: true))
                            },
                            onFindOnPage: { tab in
                                model.selectTab(tab.id)
                                isTabDrawerPresented = false
                                pages.activePage?.presentFind()
                            },
                            onToggleAdBlockerForTab: { tab, blockingSwitch in
                                onToggleAdBlockerForTab(tab, blockingSwitch)
                            }
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                }
            } else if let space = activeSpace {
                OrbitMobileLockedSpaceView(space: space, spaceAccess: spaceAccess, cornerRadius: 12)
                    .padding(16)
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.5)

            // Quiet bottom bar: Back/Forward/Reload + optional Downloads + Settings gear.
            HStack(spacing: 12) {
                if let page = activePage {
                    drawerBarButton(
                        systemImage: "arrow.left",
                        label: "Back",
                        isEnabled: page.live.canGoBack
                    ) {
                        page.goBack()
                    }
                    drawerBarButton(
                        systemImage: "arrow.right",
                        label: "Forward",
                        isEnabled: page.live.canGoForward
                    ) {
                        page.goForward()
                    }
                    drawerBarButton(
                        systemImage: page.live.isLoading ? "xmark" : "arrow.clockwise",
                        label: page.live.isLoading ? "Stop" : "Reload"
                    ) {
                        page.reloadOrStop()
                    }
                }

                Spacer(minLength: 0)

                if hasActiveDownloads {
                    drawerBarButton(
                        systemImage: "arrow.down.circle",
                        label: "Downloads",
                        fontSize: 15,
                        tint: palette.secondaryText,
                        action: onOpenDownloads
                    )
                }

                drawerBarButton(
                    systemImage: "gearshape",
                    label: "Settings",
                    fontSize: 15,
                    tint: palette.secondaryText,
                    action: onOpenSettings
                )
            }
            .padding(.horizontal, 16)
            .frame(height: 48)
        }
    }

    // MARK: - Helpers & Computed Titles

    private func drawerBarButton(
        systemImage: String,
        label: LocalizedStringKey,
        fontSize: CGFloat = 14,
        tint: Color? = nil,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            isTabDrawerPresented = false
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(isEnabled ? (tint ?? palette.primaryText) : palette.disabledIcon)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(label))
    }

    @discardableResult
    private func switchTabBySwipe(direction: Int) -> Bool {
        guard let space = activeSpace, !spaceAccess.isLocked(space) else { return false }
        let tabs = OrbitMobileTokens.orbitVisibleTabs(in: space)
        guard tabs.count > 1 else { return false }
        guard let currentID = browser.shownTab?.id,
            let currentIndex = tabs.firstIndex(where: { $0.id == currentID })
        else {
            guard let first = tabs.first else { return false }
            model.showSwipedTab(first.id)
            return true
        }
        let targetIndex = (currentIndex + direction + tabs.count) % tabs.count
        model.showSwipedTab(tabs[targetIndex].id)
        return true
    }

    private var openTabCount: Int {
        guard let space = activeSpace, !spaceAccess.isLocked(space) else { return 0 }
        return OrbitMobileTokens.orbitVisibleTabs(in: space).count
    }

    private var isShowingEmptyState: Bool {
        guard let tab = browser.shownTab else { return true }
        return tab.surface == .startPage || tab.nativeView == .gettingStarted
    }

    private var capsuleTitle: String {
        if isSpaceLocked {
            return String(localized: "Locked Space")
        }
        if let tab = browser.shownTab {
            if tab.surface == .startPage || tab.nativeView == .gettingStarted {
                return String(localized: "Search or enter address")
            }
            if tab.nativeView == .ask {
                return String(localized: "Ask")
            }
            if let host = OrbitMobileTokens.displayHost(for: activePageURL) {
                return host
            }
            if let liveTitle = activePage?.live.title, !liveTitle.isEmpty {
                return liveTitle
            }
            if !tab.displayTitle.isEmpty {
                return tab.displayTitle
            }
        }
        return String(localized: "Search or enter address")
    }

    private var tuckedHostTitle: String {
        if isSpaceLocked {
            return String(localized: "Locked Space")
        }
        return OrbitMobileTokens.displayHost(for: activePageURL) ?? capsuleTitle
    }
}
