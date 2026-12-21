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
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var locked: Bool { model.selectedSpaceIsLocked }

    // AppKit expands the principal item to its maximum before overflowing
    // trailing actions. Reserve matching gutters so the field stays centered.
    private var availableWidth: CGFloat {
        let gutter: CGFloat = model.browser.spaceModels.count > 1 && !sidebar ? 320 : 240
        return max(160, detailWidth - 2 * gutter)
    }

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "sidebar", placement: .navigation) {
            Button("Toggle Sidebar", systemImage: "sidebar.left", action: onToggleSidebar)
                .contextMenu {
                    BrowserLayoutPicker(layout: $layout)
                    Divider()
                    BrowserCustomizeToolbarButton()
                }
        }
        ToolbarItem(id: "spaces", placement: .navigation) {
            if model.browser.spaceModels.count > 1 && !sidebar {
                OrbitSpacePickerView(model: model)
            }
        }
        ToolbarItem(id: "back", placement: .navigation) {
            Button("Back", systemImage: "chevron.left") { model.pages.goBack() }
                .disabled(locked || !model.pages.canGoBack)
        }
        ToolbarItem(id: "forward", placement: .navigation) {
            Button("Forward", systemImage: "chevron.right") { model.pages.goForward() }
                .disabled(locked || !model.pages.canGoForward)
        }
        ToolbarItem(id: "blocking", placement: .navigation) {
            BrowserBlockingMenu(model: model)
        }
        ToolbarItem(id: "location", placement: .principal) {
            let tabs = OrbitTopbarView(model: model, compact: true, editor: editor)
            if layout.inline && tabs.needsStrip && tabs.supportsInlineEditing {
                let maximum = min(availableWidth, tabs.compactWidth)
                tabs.frame(minWidth: 160, idealWidth: maximum, maxWidth: maximum)
            } else {
                Group {
                    if let editor { editor } else { BrowserLocationButton(model: model) }
                }
                .frame(minWidth: 120, idealWidth: min(availableWidth, 620), maxWidth: min(availableWidth, 620))
            }
        }
        .customizationBehavior(.disabled)
        ToolbarItem(id: "downloads") {
            OrbitDownloadsButton(model: model)
        }
        ToolbarItem(id: "activity") {
            if canShowAsk {
                OrbitAgentBeadsButton(
                    ohm: ohm, controller: agentBeads, activeDrawerThreadID: activeDrawerThreadID,
                    currentSpaceID: model.browser.shownSpace?.id, isOnAskTab: false)
            }
        }
        ToolbarItem(id: "askTab") {
            if canShowAsk {
                Button("Open Ask in Tab", systemImage: "sparkles", action: onAskTab)
                    .help("Open Ask in Tab")
            }
        }
        ToolbarItem(id: "ask") {
            if canShowAsk {
                Button("Ask", systemImage: "sidebar.right", action: onAsk)
                    .help("Toggle Ask Sidebar (⌥⌘A)")
            }
        }
        ToolbarItem(id: "newTab") {
            Button("New Tab", systemImage: "plus", action: model.openNewTab).disabled(locked)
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

    private var page: BrowserPage? {
        model.selectedSpaceIsLocked || model.browser.shownTab?.surface.showsPage != true ? nil : model.pages.activePage
    }

    private var isPlaceholder: Bool {
        location.isEmpty && !model.isShowingAskSurface && (!compact || model.browser.shownTab?.nativeView == nil)
    }

    private var location: String {
        guard !model.selectedSpaceIsLocked, model.browser.shownTab?.surface.showsPage == true else { return "" }
        return page?.live.displayURL?.absoluteString ?? model.browser.shownTab?.url ?? ""
    }

    private var label: String {
        if model.selectedSpaceIsLocked { return String(localized: "Locked") }
        if model.isShowingAskSurface { return String(localized: "Ask") }
        if location.isEmpty {
            if compact, let view = model.browser.shownTab?.nativeView { return String(localized: view.title) }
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
            if inSidebar { BrowserBlockingMenu(model: model) }
            Button {
                model.chrome.openLocation(location)
            } label: {
                HStack(spacing: 5) {
                    if model.isShowingAskSurface {
                        Image(systemName: "sparkles")
                    } else if !model.selectedSpaceIsLocked, !inSidebar, !model.browser.isPrivateBrowsing,
                        let tab = model.browser.shownTab, !location.isEmpty || (compact && tab.nativeView != nil)
                    {
                        OrbitTabFaviconView(
                            tab: tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
                    } else if model.browser.isPrivateBrowsing {
                        Image(systemName: "hand.raised.fill")
                    } else if location.isEmpty && !inSidebar && !compact {
                        Image(systemName: model.selectedSpaceIsLocked ? "lock.fill" : "magnifyingglass")
                    }
                    Text(verbatim: label).lineLimit(1).truncationMode(.middle)
                }
                .font(inSidebar ? .system(size: 13, weight: .medium) : .body)
                .foregroundStyle(isPlaceholder && !inSidebar ? .secondary : .primary)
                .frame(
                    maxWidth: .infinity, minHeight: inSidebar ? OrbitSidebarMetrics.rowHeight : 30,
                    alignment: inSidebar || (isPlaceholder && !compact) ? .leading : .center
                )
                .contentShape(Rectangle())
            }
            .padding(.leading, !inSidebar && page != nil ? 26 : 0)
            .accessibilityLabel("Smart Search Field")
            .accessibilityValue(label)
            if inSidebar {
                let actions = model.commandActions(windows: windows, layoutDirection: layoutDirection)
                Menu {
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
                        Button("Actual Size", action: actions.resetZoom)
                        Divider()
                    }
                    Button("Settings…", systemImage: "gearshape") {
                        guard let space = model.browser.shownSpace, !model.selectedSpaceIsLocked else { return }
                        windows?.openSettings(
                            .general, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
                    }
                } label: {
                    Label("Page Menu", systemImage: "slider.horizontal.3")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 28)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
            } else if let page {
                let loading = page.live.isLoading
                Button {
                    model.pages.reloadOrStop()
                } label: {
                    Image(systemName: loading ? "xmark" : "arrow.clockwise").frame(width: 22, height: 26)
                }
                .accessibilityLabel(loading ? "Stop Loading" : "Reload")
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
