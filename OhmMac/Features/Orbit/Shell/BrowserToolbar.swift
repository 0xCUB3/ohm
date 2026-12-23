import AppKit
import Observation
import SwiftUI

/// What the toolbar's items show and do. The window's shell keeps it current, and each item reads only what
/// it shows, so a change to one leaves the others alone.
@Observable
@MainActor
final class BrowserToolbarState {
    // MARK: - Types

    /// What the items do in the shell, whose anchor in the window owns this.
    final class Actions {
        var toggleSidebar: @MainActor () -> Void = {}
        var setLayout: @MainActor (BrowserTabLayout) -> Void = { _ in }
        var ask: @MainActor () -> Void = {}
        var askTab: @MainActor () -> Void = {}
        var editor: @MainActor () -> OrbitCommandPaletteOverlay? = { nil }
    }

    // MARK: - Variables

    let model: BrowserRootModel
    let agentBeads: OrbitAgentBeadsController
    let askHeader: OrbitAskHeader
    @ObservationIgnored weak var actions: Actions?
    @ObservationIgnored weak var ohm: OhmIntelligenceHost?
    @ObservationIgnored weak var windows: BrowserMacWindows?
    var style = BrowserWindowToolbar.Style.none
    var layout = BrowserTabLayout.standard
    var showsSidebar = false
    var isEditing = false
    /// Whether the sidebar has slid all the way in.
    var hasSidebar = false
    /// Whether the window has Ask at all, which a private one doesn't.
    var hasAsk = false
    var canShowAsk = false
    var activeDrawerThreadID: UUID?
    /// Where the page is in the window, which the toolbar reads from the window's own splits.
    var page: ClosedRange<CGFloat> = 0...0 { didSet { pageWidth = page.upperBound - page.lowerBound } }
    /// The toolbar fits the address field to this in the layout it changes in, and has nothing else to do for it.
    @ObservationIgnored private var pageWidth: CGFloat = 0

    var isLocked: Bool { model.selectedSpaceIsLocked }
    var extensions: WebKitExtensionActions { WebKitExtensionActions(model: model) }
    var commandActions: BrowserCommandActions {
        model.commandActions(
            windows: windows,
            layoutDirection: NSApp.userInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight)
    }
    var activityButton: OrbitAgentBeadsButton {
        OrbitAgentBeadsButton(
            ohm: ohm, controller: agentBeads, activeDrawerThreadID: activeDrawerThreadID,
            currentSpaceID: model.browser.shownSpace?.id)
    }

    /// How narrow and how wide the address field may be. In Compact the tabs around it have all the room between
    /// the buttons beside them, whichever the person has there, and place themselves in it. The toolbar lays
    /// nothing out as tabs come and go.
    var locationWidths: ClosedRange<CGFloat> {
        let field = Self.fieldWidth(besidePageOf: pageWidth, besideSidebar: showsSidebar)
        let isInline = layout.inline && OrbitTopbarView(model: model, compact: true).supportsInlineEditing
        return field...(isInline ? max(field, pageWidth) : field)
    }

    // MARK: - Initializers

    init(model: BrowserRootModel, agentBeads: OrbitAgentBeadsController, askHeader: OrbitAskHeader) {
        self.model = model
        self.agentBeads = agentBeads
        self.askHeader = askHeader
    }

    // MARK: - Actions - Hosting

    func host(_ view: some View) -> NSView {
        BrowserToolbarHost(rootView: view.modifier(BrowserToolbarContext(state: self)))
    }

    func menu(_ view: some View) -> NSMenu {
        NSHostingMenu(rootView: view.modifier(BrowserToolbarContext(state: self)))
    }

    func popover(@ViewBuilder _ content: @escaping () -> some View) -> NSViewController {
        let controller = NSHostingController(
            rootView: BrowserToolbarPopover.Content(content: content).modifier(BrowserToolbarContext(state: self)))
        controller.sizingOptions = .preferredContentSize
        return controller
    }

    // MARK: - Actions - Layout

    /// What the toolbar keeps beside the address field when all else is in its overflow menu: that menu, and the
    /// window's own buttons and the sidebar's where no sidebar holds them.
    private nonisolated static func gutter(besideSidebar: Bool) -> CGFloat { besideSidebar ? 72 : 192 }

    /// The least width an address is readable in.
    private nonisolated static let minimumFieldWidth: CGFloat = 256

    /// How wide the page stays while Ask and the window get narrower, for the field above it.
    nonisolated static func minimumPageWidth(besideSidebar: Bool) -> CGFloat {
        minimumFieldWidth + gutter(besideSidebar: besideSidebar)
    }

    /// Safari's width for the address field: 41% of the width it is centered in, and no less than reads as an
    /// address. Buttons go to the overflow menu before it gets narrower. A field any wider than what is left
    /// beside that menu would go there itself.
    nonisolated static func fieldWidth(besidePageOf width: CGFloat, besideSidebar: Bool = false) -> CGFloat {
        min(max(minimumFieldWidth, (width * 0.41).rounded(.up)), max(96, width - gutter(besideSidebar: besideSidebar)))
    }

    /// Where a strip of tabs goes in `room`: around `center` while it has a comfortable width there, else past it
    /// on the side with room left. It is never wider than `most`.
    nonisolated static func stripSpan(
        in room: ClosedRange<CGFloat>, around center: CGFloat, comfortable: CGFloat, most: CGFloat
    ) -> ClosedRange<CGFloat> {
        let centered = 2 * min(center - room.lowerBound, room.upperBound - center)
        let width = max(0, min(room.upperBound - room.lowerBound, most, max(centered, comfortable)))
        let start = max(room.lowerBound, min(center - width / 2, room.upperBound - width))
        return start...(start + width)
    }

    // MARK: - Mutators

    /// Sets `value` where it is a new one, so what shows it is left alone otherwise.
    func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<BrowserToolbarState, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }
}

/// Hosts a view in a toolbar item, out of VoiceOver's way. The toolbar names an item's view after the item, which
/// makes a group around a control of the same name, and gives that name to whatever is directly inside.
class BrowserToolbarHost<Content: View>: NSHostingView<Content> {
    override func isAccessibilityElement() -> Bool { false }
    override func setAccessibilityLabel(_ label: String?) {}
}

/// Gives the window the toolbar and keeps its state current, from the shell's background.
struct BrowserToolbarBridge: NSViewRepresentable {
    // MARK: - Types

    final class Anchor: NSView {
        let actions = BrowserToolbarState.Actions()
        var toolbar: BrowserWindowToolbar?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { toolbar?.attach(to: window) }
        }
    }

    // MARK: - Variables

    let model: BrowserRootModel
    let agentBeads: OrbitAgentBeadsController
    let askHeader: OrbitAskHeader
    let update: @MainActor (BrowserToolbarState, BrowserToolbarState.Actions) -> Void

    // MARK: - Actions - View

    func makeCoordinator() -> BrowserWindowToolbar {
        BrowserWindowToolbar(state: BrowserToolbarState(model: model, agentBeads: agentBeads, askHeader: askHeader))
    }

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.toolbar = context.coordinator
        context.coordinator.state.actions = anchor.actions
        return anchor
    }

    func updateNSView(_ anchor: Anchor, context: Context) {
        update(context.coordinator.state, anchor.actions)
        // The shell updates again as its panes are laid out, which is after the window first has it.
        Task { [toolbar = context.coordinator] in toolbar.findSplits() }
    }
}

/// What the shell's environment gives its views, for those the toolbar hosts outside it.
struct BrowserToolbarContext: ViewModifier {
    let state: BrowserToolbarState

    func body(content: Content) -> some View {
        content
            .environment(state.model)
            .environment(state.ohm)
            .environment(\.browserMacWindows, state.windows)
    }
}

// MARK: - Items

struct BrowserToolbarSidebarButton: View {
    let state: BrowserToolbarState

    var body: some View {
        Button(state.showsSidebar ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left") {
            state.actions?.toggleSidebar()
        }
        .labelStyle(.iconOnly)
        .contextMenu {
            BrowserLayoutPicker(layout: Binding(get: { state.layout }, set: { state.actions?.setLayout($0) }))
            Divider()
            BrowserCustomizeToolbarButton()
        }
    }
}

struct BrowserToolbarHistory: View {
    let model: BrowserRootModel

    var body: some View {
        ControlGroup {
            BrowserHistoryMenu(model: model, direction: .back)
            BrowserHistoryMenu(model: model, direction: .forward)
        }
        .controlGroupStyle(.navigation)
        .menuIndicator(.hidden)
        // The group keeps the enabled states it was made with, so it is made again for new ones.
        .id([model.pages.canGoBack, model.pages.canGoForward, model.selectedSpaceIsLocked])
    }
}

/// Back and forward where the toolbar has room for a menu only.
struct BrowserHistoryCommands: View {
    let model: BrowserRootModel

    var body: some View {
        ForEach([BrowserHistoryDirection.back, .forward], id: \.symbol) { direction in
            Button(direction.title, systemImage: direction.symbol) {
                model.chrome.dismissCommandPalette()
                direction.navigate(model.pages)
            }
            .disabled(model.selectedSpaceIsLocked || !direction.canNavigate(model.pages))
        }
        .labelStyle(.titleAndIcon)
    }
}

struct BrowserToolbarActivity: View {
    let state: BrowserToolbarState

    var body: some View { state.activityButton }
}

/// The address field, or in Compact the tabs around it, as wide as the toolbar makes it.
struct BrowserToolbarLocation: View {
    let state: BrowserToolbarState

    var body: some View {
        let editor = state.isEditing ? state.actions?.editor() : nil
        if state.layout.inline, OrbitTopbarView(model: state.model, compact: true).supportsInlineEditing {
            OrbitTopbarView(model: state.model, compact: true, editor: editor, page: state.page)
        } else {
            ZStack {
                if let editor { editor } else { BrowserLocationButton(model: state.model) }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .animation(nil, value: editor != nil)
            .modifier(OrbitTabStripSurface(isShown: true))
        }
    }
}

/// Holds the address field to the widths the state gives it. Measuring what it shows instead would measure every
/// tab, and lay the toolbar out, each time one of them changed.
final class BrowserToolbarLocationHost: BrowserToolbarHost<
    ModifiedContent<BrowserToolbarLocation, BrowserToolbarContext>
>
{
    // MARK: - Variables

    private lazy var narrowest = widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
    private lazy var widest = widthAnchor.constraint(lessThanOrEqualToConstant: 0)

    // MARK: - Initializers

    convenience init(state: BrowserToolbarState) {
        self.init(
            rootView: ModifiedContent(
                content: BrowserToolbarLocation(state: state), modifier: BrowserToolbarContext(state: state)))
        sizingOptions = []
        fit(state.locationWidths)
        NSLayoutConstraint.activate([narrowest, widest, heightAnchor.constraint(equalToConstant: 36)])
    }

    // MARK: - Mutators

    func fit(_ widths: ClosedRange<CGFloat>) {
        if narrowest.constant != widths.lowerBound { narrowest.constant = widths.lowerBound }
        if widest.constant != widths.upperBound { widest.constant = widths.upperBound }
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
    /// Whether the address opens out of a pinned tab, whose own icon stays where it was in front of it.
    var followsPin = false
    /// Whether there is room beside the address for what else a page says. A narrow tab keeps all it has for the address.
    @State private var isRoomy = true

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
            if inSidebar {
                let blocking = BrowserBlockingButton(model: model)
                if blocking.canAct { blocking.buttonStyle(BrowserFieldButtonStyle()) }
            }
            Button {
                model.chrome.openLocation(location)
            } label: {
                HStack(spacing: 5) {
                    if model.isShowingAskSurface {
                        Image(systemName: "sparkles")
                    } else if !model.selectedSpaceIsLocked, !inSidebar, !model.browser.isPrivateBrowsing,
                        let tab = model.browser.shownTab,
                        !followsPin, !location.isEmpty || (compact && !isPlaceholder && tab.nativeView != nil)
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
                    OrbitFadingTitle(
                        text: label,
                        font: .systemFont(ofSize: 13, weight: inSidebar || isPlaceholder ? .medium : .regular))
                }
                .font(inSidebar || isPlaceholder ? .system(size: 13, weight: .medium) : .body)
                .foregroundStyle(isPlaceholder && !inSidebar ? .secondary : .primary)
                .frame(
                    maxWidth: .infinity, minHeight: inSidebar ? OrbitSidebarMetrics.rowHeight : 32,
                    alignment: inSidebar || isPlaceholder || followsPin ? .leading : .center
                )
                .contentShape(Rectangle())
            }
            .padding(.leading, followsPin ? 24 : !inSidebar && page != nil && isRoomy ? 26 : 0)
            .accessibilityLabel("Smart Search Field")
            .accessibilityValue(label)
            .modifier(
                LocationContextMenuModifier(enabled: !inSidebar) {
                    locationContextMenu
                }
            )
            if let page {
                if isRoomy { BrowserEngineIndicator(page: page) }
                BrowserTranslationButton(page: page)
            }
            if inSidebar {
                Menu {
                    pageMenuItems
                } label: {
                    Label("Page Menu", systemImage: "slider.horizontal.3")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.button)
                .buttonStyle(BrowserFieldButtonStyle())
                .menuIndicator(.hidden)
            } else if page != nil {
                BrowserReloadButton(model: model, symbolSize: 13, frameSize: CGSize(width: 24, height: 24))
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, inSidebar ? 12 : 8)
        .onGeometryChange(for: Bool.self) {
            inSidebar || $0.size.width >= 240
        } action: {
            isRoomy = $0
        }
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
                OrbitTabContextMenuContent(tab: tab, space: space, model: model, isInStrip: true)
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
                    if let page, !page.readerModeState.isActive {
                        BrowserTranslationMenuItem(translation: page.translation)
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
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(BrowserFieldButtonStyle(symbolSize: symbolSize, size: frameSize))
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
        .labelStyle(.titleAndIcon)
    }
}
