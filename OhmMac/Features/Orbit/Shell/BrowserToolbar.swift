import SwiftUI

struct BrowserToolbar: CustomizableToolbarContent {
    // MARK: - Variables

    let model: BrowserRootModel
    @Binding var layout: BrowserTabLayout
    let sidebar: Bool
    let detailWidth: CGFloat
    let editor: OrbitCommandPaletteOverlay?
    let onToggleSidebar: () -> Void
    let agentBeads: OrbitAgentBeadsController
    let activeDrawerThreadID: UUID?
    let canShowAsk: Bool
    let onAsk: () -> Void
    let onAskTab: () -> Void
    /// What the toolbar's own ground calls for, which a page's color can change.
    let scheme: ColorScheme
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection

    private var locked: Bool { model.selectedSpaceIsLocked }
    private var stripDrawsGlass: Bool {
        if #available(macOS 26, *) { true } else { false }
    }
    private var extensions: WebKitExtensionActions { WebKitExtensionActions(model: model) }

    // AppKit expands the principal item to its maximum before overflowing
    // trailing actions. Reserve matching gutters so the field stays centered.
    private var availableWidth: CGFloat {
        let leading: CGFloat = model.browser.spaceModels.count > 1 && !sidebar ? 345 : 290
        // Six buttons at most, then an icon for each extension.
        let trailing = 24 + 37 * CGFloat(6 + extensions.items.count(where: \.isPinned))
        return max(160, detailWidth - 2 * max(leading, trailing))
    }

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "sidebar", placement: leading) {
            Group {
                Button("Toggle Sidebar", systemImage: "sidebar.left", action: onToggleSidebar)
                    .contextMenu {
                        BrowserLayoutPicker(layout: $layout)
                        Divider()
                        BrowserCustomizeToolbarButton()
                    }
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("sidebar"))
        ToolbarItem(id: "spaces", placement: leading) {
            Group {
                if model.browser.spaceModels.count > 1 && !sidebar {
                    OrbitSpacePickerView(model: model)
                }
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("spaces"))
        navigationSpacer
        ToolbarItem(id: "history", placement: leading) {
            Group {
                ControlGroup {
                    BrowserHistoryMenu(model: model, direction: .back)
                    BrowserHistoryMenu(model: model, direction: .forward)
                }
                .controlGroupStyle(.navigation)
                .menuIndicator(.hidden)
                // The group keeps the enabled states it was made with, so it is made again for new ones.
                .id([model.pages.canGoBack, model.pages.canGoForward, locked])
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("history"))
        navigationSpacer
        ToolbarItem(id: "blocking", placement: leading) {
            Group {
                BrowserBlockingButton(model: model)
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("blocking"))
        flexibleSpacer
        ToolbarItem(id: "location", placement: center) {
            Group {
                let tabs = OrbitTopbarView(model: model, compact: true, editor: editor)
                if layout.inline && tabs.supportsInlineEditing {
                    // Where the strip draws its own glass, the item never changes size, so the toolbar
                    // lays nothing out while tabs move.
                    let maximum = stripDrawsGlass ? availableWidth : min(availableWidth, tabs.compactWidth)
                    tabs.frame(minWidth: 160, idealWidth: maximum, maxWidth: maximum)
                } else {
                    ZStack {
                        if let editor { editor } else { BrowserLocationButton(model: model) }
                    }
                    .frame(minWidth: 120, idealWidth: min(availableWidth, 620), maxWidth: min(availableWidth, 620))
                    .frame(height: 32)
                    .animation(nil, value: editor != nil)
                    .modifier(OrbitTabStripSurface(isShown: layout.inline))
                }
            }
            .environment(\.colorScheme, scheme)
        }
        .customizationBehavior(.disabled)
        .withoutSharedGlass(layout.inline)
        flexibleSpacer
        ForEach(extensions.items) { item in
            ToolbarItem(id: item.id) {
                Group {
                    extensions.button(for: item)
                }
                .environment(\.colorScheme, scheme)
            }
            .startsHidden(!item.isPinned)
        }
        ToolbarItem(id: "downloads") {
            Group {
                OrbitDownloadsButton(model: model)
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("downloads"))
        ToolbarItem(id: "share") {
            Group {
                let actions = model.commandActions(windows: windows, layoutDirection: layoutDirection)
                Button("Share", systemImage: "square.and.arrow.up") {
                    actions.perform(.sharePage)
                }
                .disabled(locked || !actions.canPerform(.sharePage) || actions.commandPage?.linkToCopy == nil)
                .help("Share")
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("share"))
        ToolbarItem(id: "activity") {
            Group {
                if canShowAsk {
                    OrbitAgentBeadsButton(
                        ohm: ohm, controller: agentBeads, activeDrawerThreadID: activeDrawerThreadID,
                        currentSpaceID: model.browser.shownSpace?.id, isOnAskTab: false)
                }
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("activity"))
        ToolbarItem(id: "askTab") {
            Group {
                if canShowAsk {
                    Button("Open Ask in Tab", systemImage: "sparkles", action: onAskTab)
                        .help("Open Ask in Tab")
                }
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("askTab"))
        ToolbarItem(id: "ask") {
            Group {
                if canShowAsk {
                    Button("Ask", systemImage: "sidebar.right", action: onAsk)
                        .help("Toggle Ask Sidebar (⌥⌘A)")
                }
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("ask"))
        ToolbarItem(id: "newTab") {
            Group {
                Button("New Tab", systemImage: "plus", action: model.openNewTab).disabled(locked)
            }
            .environment(\.colorScheme, scheme)
        }
        .startsHidden(BrowserToolbarArrangement.hides("newTab"))
    }

    /// Each group sits in its own glass, as Safari's do, so pressing one leaves the others still.
    /// Where the buttons before the address field start out. The system keeps navigation items at the
    /// leading edge for good, so where spacers can hold them there instead, any button can go anywhere.
    private var leading: ToolbarItemPlacement {
        if #available(macOS 26, *) { .automatic } else { .navigation }
    }

    /// The window's arrangement centers the address field where it is an ordinary item.
    private var center: ToolbarItemPlacement {
        if #available(macOS 26, *) { .automatic } else { .principal }
    }

    @ToolbarContentBuilder private var navigationSpacer: some CustomizableToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.fixed) }
    }

    @ToolbarContentBuilder private var flexibleSpacer: some CustomizableToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.flexible) }
    }
}

extension CustomizableToolbarContent {
    /// Leaves an item's glass to the item, where it draws its own.
    @ToolbarContentBuilder
    fileprivate func withoutSharedGlass(_ isHidden: Bool) -> some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(isHidden ? .hidden : .automatic)
        } else {
            self
        }
    }

    /// Leaves an item the person removed to the customization palette.
    fileprivate func startsHidden(_ hidden: Bool) -> some CustomizableToolbarContent {
        defaultCustomization(hidden ? .hidden : .automatic)
    }
}

/// Keeps a window's extension icons and the extensions' records in step, whichever the person changed.
struct BrowserToolbarExtensions: ViewModifier {
    // MARK: - Variables

    let model: BrowserRootModel
    private var extensions: WebKitExtensionActions { WebKitExtensionActions(model: model) }

    // MARK: - Actions - Layout

    func body(content: Content) -> some View {
        content
            .onChange(of: extensions.items) { _, items in
                guard let window = model.pages.presentationWindow else { return }
                // The toolbar learns of a new item in the same update.
                Task { BrowserToolbarArrangement.show(items, in: window) }
            }
            .onReceive(NotificationCenter.default.publisher(for: BrowserToolbarArrangement.extensionsChanged)) {
                guard let window = $0.object as? NSWindow, window === model.pages.presentationWindow else { return }
                let shown = BrowserToolbarArrangement.shownExtensions(in: window)
                let changed = extensions.items.filter { $0.isPinned != shown.contains($0.extensionID) }
                extensions.setPinned(true, changed.filter { !$0.isPinned }.map(\.extensionID))
                extensions.setPinned(false, changed.filter(\.isPinned).map(\.extensionID))
            }
    }
}

struct BrowserLayoutPicker: View {
    @Binding var layout: BrowserTabLayout

    var body: some View {
        Picker("Tab Layout", selection: $layout) {
            ForEach(BrowserTabLayout.all) { style in
                Label(style.title, systemImage: style.symbol).tag(style)
            }
        }
    }
}

/// Both the sidebar and toolbar use the core's published host when an address is at rest.
struct BrowserLocationButton: View {
    // MARK: - Variables

    let model: BrowserRootModel

    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var inSidebar = false
    var compact = false
    var showsCloseButton = false

    private var page: BrowserPage? {
        model.selectedSpaceIsLocked || model.browser.shownTab?.surface.showsPage != true ? nil : model.pages.activePage
    }

    private var isPlaceholder: Bool {
        location.isEmpty && !model.isShowingAskSurface
            && (!compact || model.browser.shownTab?.nativeView == nil || model.browser.shownTab?.surface == .startPage)
    }

    private var location: String {
        guard !model.selectedSpaceIsLocked, model.browser.shownTab?.surface.showsPage == true else { return "" }
        return page?.live.displayURL?.absoluteString ?? model.browser.shownTab?.url ?? ""
    }

    private var label: String {
        if model.selectedSpaceIsLocked { return String(localized: "Locked") }
        if model.isShowingAskSurface { return String(localized: "Ask") }
        if location.isEmpty {
            if compact, let view = model.browser.shownTab?.nativeView, model.browser.shownTab?.surface != .startPage {
                return String(localized: view.title)
            }
            if inSidebar && !model.browser.isPrivateBrowsing {
                if let view = model.browser.shownTab?.nativeView { return String(localized: view.title) }
                return String(localized: "New Tab")
            }
            return model.browser.isPrivateBrowsing
                ? String(localized: "Private Browsing") : String(localized: "Search or enter website name")
        }
        if inSidebar, location.hasPrefix("data:") { return "data:" }
        return BrowserAddressPresentation.publishedHost(page?.live.displayAddress, spelling: page?.live.address)
            ?? BrowserAddressPresentation(location).domain
    }

    var body: some View {
        HStack(spacing: 4) {
            if inSidebar { BrowserBlockingButton(model: model) }
            Button {
                model.chrome.openLocation(location)
            } label: {
                HStack(spacing: 5) {
                    if model.isShowingAskSurface {
                        Image(systemName: "sparkles")
                    } else if !model.selectedSpaceIsLocked, !inSidebar, !model.browser.isPrivateBrowsing,
                        let tab = model.browser.shownTab,
                        !location.isEmpty || (compact && !isPlaceholder && tab.nativeView != nil)
                    {
                        OrbitTabFaviconView(
                            tab: tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
                    } else if model.browser.isPrivateBrowsing {
                        Image(systemName: "hand.raised.fill")
                            .opacity(isPlaceholder && showsCloseButton ? 0 : 1)
                    } else if location.isEmpty && !inSidebar {
                        Image(systemName: model.selectedSpaceIsLocked ? "lock.fill" : "magnifyingglass")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 16)
                            .opacity(showsCloseButton ? 0 : 1)
                    }
                    Text(verbatim: label).lineLimit(1).truncationMode(.middle)
                }
                .font(inSidebar || isPlaceholder ? .system(size: 13, weight: .medium) : .body)
                .foregroundStyle(isPlaceholder && !inSidebar ? .secondary : .primary)
                .frame(
                    maxWidth: .infinity, minHeight: inSidebar ? OrbitSidebarMetrics.rowHeight : 32,
                    alignment: inSidebar || isPlaceholder ? .leading : .center
                )
                .contentShape(Rectangle())
            }
            .padding(.leading, !inSidebar && page != nil ? 26 : 0)
            .accessibilityLabel("Smart Search Field")
            .accessibilityValue(label)
            .modifier(
                LocationContextMenuModifier(enabled: !inSidebar) {
                    locationContextMenu
                }
            )
            if let page { BrowserEngineIndicator(page: page) }
            if inSidebar {
                Menu {
                    pageMenuItems
                } label: {
                    Label("Page Menu", systemImage: "slider.horizontal.3")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 28)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
            } else if page != nil {
                BrowserReloadButton(model: model, symbolSize: 13, frameSize: CGSize(width: 22, height: 26))
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, inSidebar ? 12 : 8)
        .overlay(alignment: .bottomLeading) {
            if let page, page.live.isLoading {
                GeometryReader { proxy in
                    Capsule().fill(Color.accentColor)
                        .frame(width: proxy.size.width * max(0.04, min(1, page.estimatedProgress)))
                        .animation(reduceMotion ? nil : .linear(duration: 0.16), value: page.estimatedProgress)
                }
                .frame(height: 2)
                .padding(.horizontal, inSidebar ? 6 : 10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .disabled(model.selectedSpaceIsLocked)
    }

    // MARK: - Actions - Menus

    @ViewBuilder
    private var locationContextMenu: some View {
        Group {
            if compact, let tab = model.browser.shownTab, let space = model.browser.shownSpace {
                OrbitTabContextMenuContent(
                    tab: tab, space: space, model: model,
                    onClose: { OrbitTabActions.close(tab: tab, in: space, model: model) }
                )
                if !model.selectedSpaceIsLocked {
                    Divider()
                    Menu("Page Menu", systemImage: "slider.horizontal.3") {
                        pageMenuItems
                    }
                }
                Divider()
            } else if !model.selectedSpaceIsLocked {
                pageMenuItems
                Divider()
            }
            BrowserCustomizeToolbarButton()
        }
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private var pageMenuItems: some View {
        let actions = model.commandActions(windows: windows, layoutDirection: layoutDirection)
        Group {
            if !model.selectedSpaceIsLocked {
                if actions.hasCommandPage {
                    Button("Copy Link", systemImage: "link", action: actions.copyPageLink)
                    if actions.commandPageSupports(.find) {
                        Button("Find on Page", systemImage: "magnifyingglass", action: actions.presentFind)
                    }
                    Divider()
                }
                if actions.canZoom {
                    Button("Zoom In", systemImage: "plus.magnifyingglass", action: actions.zoomIn)
                    Button("Zoom Out", systemImage: "minus.magnifyingglass", action: actions.zoomOut)
                    Button("Actual Size", systemImage: "1.magnifyingglass", action: actions.resetZoom)
                    Divider()
                }
                Button("Settings…", systemImage: "gearshape") {
                    guard let space = model.browser.shownSpace, !model.selectedSpaceIsLocked else { return }
                    windows?.openSettings(
                        .general, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
                }
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

private struct LocationContextMenuModifier<MenuContent: View>: ViewModifier {
    let enabled: Bool
    @ViewBuilder let menuContent: () -> MenuContent

    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu(menuItems: menuContent)
        } else {
            content
        }
    }
}

struct BrowserHistoryDirection: Sendable {
    // MARK: - Static Variables

    static let back = Self(
        title: String(localized: "Back"),
        symbol: "chevron.left",
        canNavigate: { $0.canGoBack },
        history: { $0.backHistory },
        navigate: { $0.goBack() },
        navigateToItem: { $0.goBack(to: $1) }
    )

    static let forward = Self(
        title: String(localized: "Forward"),
        symbol: "chevron.right",
        canNavigate: { $0.canGoForward },
        history: { $0.forwardHistory },
        navigate: { $0.goForward() },
        navigateToItem: { $0.goForward(to: $1) }
    )

    // MARK: - Variables

    let title: String
    let symbol: String
    let canNavigate: @MainActor @Sendable (BrowserPagePool) -> Bool
    let history: @MainActor @Sendable (BrowserPagePool) -> [BrowserNavigationHistoryItem]
    let navigate: @MainActor @Sendable (BrowserPagePool) -> Void
    let navigateToItem: @MainActor @Sendable (BrowserPagePool, BrowserNavigationHistoryItem) -> Void
}

struct BrowserHistoryButton: View {
    // MARK: - Variables

    let model: BrowserRootModel
    let direction: BrowserHistoryDirection
    let symbolSize: CGFloat
    let frameSize: CGSize

    var body: some View {
        BrowserHistoryMenu(model: model, direction: direction)
            .font(.system(size: symbolSize, weight: .medium))
            .frame(width: frameSize.width, height: frameSize.height)
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
    }
}

/// Goes back or forward on a click, and lists the pages there on a press and hold.
struct BrowserHistoryMenu: View {
    // MARK: - Variables

    let model: BrowserRootModel
    let direction: BrowserHistoryDirection

    private var canNavigate: Bool {
        !model.selectedSpaceIsLocked && direction.canNavigate(model.pages)
    }

    var body: some View {
        Menu {
            history
        } label: {
            Label(direction.title, systemImage: direction.symbol)
        } primaryAction: {
            guard canNavigate else { return }
            model.chrome.dismissCommandPalette()
            direction.navigate(model.pages)
        }
        .disabled(!canNavigate)
        .help(direction.title)
    }

    @ViewBuilder private var history: some View {
        if canNavigate, let page = model.pages.activePage {
            ForEach(direction.history(model.pages)) { item in
                Button {
                    guard canNavigate, model.pages.activePage === page,
                        direction.history(model.pages).contains(item)
                    else { return }
                    model.chrome.dismissCommandPalette()
                    direction.navigateToItem(model.pages, item)
                } label: {
                    Label(item.title, systemImage: "globe")
                }
                .help(item.url.absoluteString)
            }
        }
    }
}

extension BrowserTabIconAccent {
    /// Choose a contrasting foreground for a site's declared sRGB toolbar color.
    var toolbarScheme: ColorScheme {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        return luminance < 0.179 ? .dark : .light
    }
}

struct BrowserCustomizeToolbarButton: View {
    var body: some View {
        Button("Customize Toolbar…", systemImage: "rectangle.topthird.inset.filled") {
            NSApp.keyWindow?.runToolbarCustomizationPalette(nil)
        }
    }
}
