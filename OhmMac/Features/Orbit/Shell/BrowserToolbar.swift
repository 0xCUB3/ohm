import AppKit
import Observation
import SwiftUI

/// What the toolbar's items show and do; each item reads only what it shows.
@Observable
@MainActor
final class BrowserToolbarState {
    // MARK: - Types

    final class Actions {
        var askTab: @MainActor () -> Void = {}
        var toggleAsk: @MainActor (OrbitAskPlace) -> Void = { _ in }
        var editor: @MainActor () -> OrbitCommandPaletteOverlay? = { nil }
    }

    // MARK: - Static Variables

    private nonisolated static let minimumFieldWidth: CGFloat = 256
    /// What the buttons beside the address field take of the page's width.
    private nonisolated static let gutter: CGFloat = 192
    /// What the window's buttons and the sidebar's take where no sidebar is under them.
    private nonisolated static let leadingWidth: CGFloat = 136

    // MARK: - Variables

    let model: BrowserRootModel
    let agentBeads: OrbitAgentBeadsController
    let askHeader: OrbitAskHeader
    @ObservationIgnored weak var actions: Actions?
    @ObservationIgnored weak var ohm: OhmIntelligenceHost?
    weak var softwareUpdates: BrowserSoftwareUpdateService?
    @ObservationIgnored weak var windows: BrowserMacWindows?
    @ObservationIgnored weak var paletteController: OrbitCommandPaletteController?
    /// Whether the window has the toolbar, which a page that fills it does without.
    var isShown = false
    /// Whether the sidebar of tabs is open.
    var showsSidebar = false
    /// Whether Ask's pane slides, with the toolbar laid out for where it ends up.
    var isAskSliding = false
    var layout = BrowserTabLayout.standard
    var isEditing = false
    /// Whether the window has Ask at all, which a locked Space keeps from use.
    var hasAsk = false
    var canUseAsk = false
    /// Whether the window can show Ask's sidebar as it is, with no Ask tab in the way.
    var canShowAsk = false
    /// Whether Ask can go to the sidebar, from a full Ask tab too.
    var offersAskSidebar = false
    /// Where Ask shows now.
    var shownAskPlace: OrbitAskPlace? {
        model.isShowingAskSurface ? .tab : model.chrome.isAskDrawerPresented ? .sidebar : nil
    }
    var activeDrawerThreadID: UUID?
    var page: ClosedRange<CGFloat> = 0...BrowserMacWindowKind.browserContentSize.width {
        didSet { pageWidth = page.upperBound - page.lowerBound }
    }
    @ObservationIgnored private var pageWidth: CGFloat = BrowserMacWindowKind.browserContentSize.width

    var setupCompleted: Bool { model.browser.core.state.setupCompleted != false }
    var isLocked: Bool { model.selectedSpaceIsLocked }
    var extensions: WebKitExtensionActions { WebKitExtensionActions(model: model) }
    var commandActions: BrowserCommandActions {
        model.commandActions(
            windows: windows,
            layoutDirection: NSApp.userInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight)
    }
    var activityButton: OrbitAgentBeadsButton {
        OrbitAgentBeadsButton(ohm: ohm, controller: agentBeads, currentSpaceID: model.browser.shownSpace?.id)
    }
    var minimumPageWidth: CGFloat { Self.minimumPageWidth(besideSidebar: showsSidebar) }
    var locationWidths: ClosedRange<CGFloat> {
        let field = Self.fieldWidth(besidePageOf: pageWidth)
        let isInline = OrbitTopbarView.usesCompactToolbar(in: model, layout: layout)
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

    nonisolated static func minimumPageWidth(besideSidebar: Bool) -> CGFloat {
        minimumFieldWidth + gutter - (besideSidebar ? leadingWidth : 0)
    }
    nonisolated static func fieldWidth(besidePageOf width: CGFloat) -> CGFloat {
        min(max(minimumFieldWidth, (width * 0.41).rounded(.up)), max(96, width - gutter))
    }
    /// The widest a tab of the compact strip gets beside a page of `width`, as in Safari.
    nonisolated static func compactTabWidth(besidePageOf width: CGFloat) -> CGFloat {
        max(280, (width * 29 / 120).rounded())
    }
    /// Where a strip `most` wide lies: centered on the page, or as near to that as `room` allows.
    nonisolated static func stripSpan(
        in room: ClosedRange<CGFloat>, around center: CGFloat, most: CGFloat
    ) -> ClosedRange<CGFloat> {
        let width = max(0, min(room.upperBound - room.lowerBound, most))
        let start = max(room.lowerBound, min(center - width / 2, room.upperBound - width))
        return start...(start + width)
    }

    // MARK: - Mutators

    func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<BrowserToolbarState, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }
}

/// Marks hosted SwiftUI toolbar views so toolbar settling never cancels their in-flight transitions.
protocol BrowserToolbarHostedView: AnyObject {}

/// Hosts a view in a toolbar item, out of VoiceOver's way so the toolbar doesn't double-wrap its label.
class BrowserToolbarHost<Content: View>: NSHostingView<Content>, BrowserToolbarHostedView {
    override func isAccessibilityElement() -> Bool { false }
    override func setAccessibilityLabel(_ label: String?) {}
}

/// Zero-size anchor placed inside the detail pane before `.inspector` so split views are discovered by walking up.
struct BrowserToolbarSplitAnchor: NSViewRepresentable {
    // MARK: - Types

    @MainActor
    final class Handle {
        weak var view: NSView?
        var onWindowChange: (@MainActor (NSView) -> Void)?
        /// Hears the width Ask's pane starts to slide to.
        var onAskSlide: (@MainActor (CGFloat) -> Void)?
    }

    final class Anchor: NSView {
        var handle: Handle?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            handle?.view = self
            handle?.onWindowChange?(self)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    // MARK: - Variables

    let handle: Handle

    // MARK: - Actions - View

    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.handle = handle
        handle.view = anchor
        return anchor
    }
    func updateNSView(_ anchor: Anchor, context: Context) {
        anchor.handle = handle
        handle.view = anchor
    }
}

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
    let splitAnchor: BrowserToolbarSplitAnchor.Handle
    let update: @MainActor (BrowserToolbarState, BrowserToolbarState.Actions) -> Void

    // MARK: - Actions - View

    func makeCoordinator() -> BrowserWindowToolbar {
        BrowserWindowToolbar(state: BrowserToolbarState(model: model, agentBeads: agentBeads, askHeader: askHeader))
    }
    func makeNSView(context: Context) -> Anchor {
        let anchor = Anchor()
        let toolbar = context.coordinator
        anchor.toolbar = toolbar
        toolbar.state.actions = anchor.actions
        anchor.addSubview(toolbar.askEdge)
        splitAnchor.onWindowChange = { [weak toolbar] in toolbar?.attachSplits(from: $0) }
        splitAnchor.onAskSlide = { [weak toolbar] in toolbar?.askSlides(to: $0) }
        if let view = splitAnchor.view, view.window != nil { toolbar.attachSplits(from: view) }
        return anchor
    }
    func updateNSView(_ anchor: Anchor, context: Context) {
        let isMirrored = context.environment.layoutDirection == .rightToLeft
        context.coordinator.askEdge.userInterfaceLayoutDirection = isMirrored ? .rightToLeft : .leftToRight
        update(context.coordinator.state, anchor.actions)
    }
}

struct BrowserToolbarContext: ViewModifier {
    let state: BrowserToolbarState
    func body(content: Content) -> some View {
        content.disabled(!state.setupCompleted).allowsHitTesting(state.setupCompleted).environment(state.model)
            .environment(state.ohm).environment(state.softwareUpdates).environment(\.browserMacWindows, state.windows)
    }
}

// MARK: - Items

struct BrowserToolbarSidebarButton: View {
    let state: BrowserToolbarState
    var body: some View {
        let title: LocalizedStringKey = state.showsSidebar ? "Hide Sidebar" : "Show Sidebar"
        Button(title, systemImage: "sidebar.left") { state.model.chrome.toggleSidebar() }
            .labelStyle(.iconOnly).help(title).contextMenu { BrowserToolbarMenuItems() }
    }
}

/// Ask's two places in one glass, as Back and Forward are: a tab of its own, and the sidebar beside the page.
struct BrowserToolbarAsk: View {
    let state: BrowserToolbarState
    var body: some View {
        ControlGroup {
            BrowserAskCommands(state: state)
        }
        .controlGroupStyle(.navigation).labelStyle(.iconOnly)
        .contextMenu {
            BrowserAskCommands(state: state).labelStyle(.titleAndIcon)
            Divider()
            BrowserToolbarMenuItems()
        }
    }
}

struct BrowserAskCommands: View {
    let state: BrowserToolbarState
    var body: some View {
        OrbitAskPlaceButtons(shown: state.shownAskPlace, offersSidebar: state.offersAskSidebar) {
            state.actions?.toggleAsk($0)
        }
        .disabled(!state.canUseAsk)
    }
}

/// Opens a new tab. Held or right-clicked, it offers the tabs closed last.
struct BrowserToolbarNewTabButton: View {
    let state: BrowserToolbarState
    var body: some View {
        Menu {
            BrowserClosedTabsMenuItems(model: state.model).labelStyle(.titleAndIcon)
        } label: {
            Label("New Tab", systemImage: "plus")
        } primaryAction: {
            state.model.openNewTab()
        }
        .labelStyle(.iconOnly).menuIndicator(.hidden)
        .accessibilityElement(children: .ignore).accessibilityLabel("New Tab").accessibilityAddTraits(.isButton)
        .accessibilityAction { state.model.openNewTab() }
        .contextMenu {
            BrowserClosedTabsMenuItems(model: state.model).labelStyle(.titleAndIcon)
            Divider()
            BrowserToolbarMenuItems()
        }
        .disabled(state.isLocked).help("New Tab")
    }
}

/// The tabs closed last in the Space on show, newest first, as the menu of a New Tab button lists them.
struct BrowserClosedTabsMenuItems: View {
    // MARK: - Static Variables

    private static let limit = 10
    private static let iconSize = CGSize(width: 16, height: 16)

    // MARK: - Variables

    let model: BrowserRootModel

    // MARK: - Body

    var body: some View {
        if let space = model.browser.shownSpace, !model.spaceAccess.isLocked(space) {
            let closed = space.archive.recentlyClosed.prefix(Self.limit)
            let reopen = ShortcutCommand.reopenClosedTab
            Group {
                Button(String(localized: reopen.title), systemImage: reopen.symbol) {
                    model.chrome.dismissCommandPalette()
                    if model.browser.reopenClosedTab() { model.pages.select() }
                }
                .disabled(space.archive.entries.isEmpty)
                if !closed.isEmpty {
                    Divider()
                    ForEach(closed, id: \.tab.id) { entry in
                        Button {
                            restore(entry.tab.id, in: space)
                        } label: {
                            Label {
                                Text(verbatim: entry.tab.displayTitle)
                            } icon: {
                                icon(of: entry.tab.id)
                            }
                        }
                    }
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    /// The tab's icon at the size of a menu's, which draws an image at its own.
    private func icon(of tabID: UUID) -> Image {
        guard let favicon = model.browser.core.state.favicons.icon(of: tabID),
            let image = OrbitFaviconCache.shared.image(for: favicon, targetPoints: Self.iconSize.width)?.copy()
                as? NSImage
        else { return Image(systemName: "globe") }
        image.size = Self.iconSize
        return Image(nsImage: image)
    }

    // MARK: - Actions

    private func restore(_ tabID: UUID, in space: SpaceModel) {
        guard !model.spaceAccess.isLocked(space) else { return }
        model.chrome.dismissCommandPalette()
        if model.browser.restoreArchivedTab(tabID, matching: BrowserSpaceRuntimeAssignment(space: space)) {
            model.pages.select()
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
        .controlGroupStyle(.navigation).menuIndicator(.hidden)
    }
}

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
    var body: some View { state.activityButton.buttonStyle(.borderless).font(.system(size: 15)) }
}

struct BrowserToolbarLocation: View {
    let state: BrowserToolbarState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    var body: some View {
        // As the toolbar rearranges, AppKit names what lies directly in an item after it. The group takes that name,
        // which would otherwise replace each pin's own.
        content.accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var content: some View {
        let editor = (state.paletteController?.isPresented ?? state.isEditing) ? state.actions?.editor() : nil
        if OrbitTopbarView.usesCompactToolbar(in: state.model, layout: state.layout) {
            OrbitTopbarView(
                model: state.model, compact: true, editor: editor, page: state.page, isSliding: state.isAskSliding)
        } else {
            let showsSeparateStrip = OrbitTopbarView.showsSeparateStrip(in: state.model, layout: state.layout)
            let space = state.model.browser.shownSpace
            let agents =
                (!showsSeparateStrip && !state.layout.showsSidebar)
                ? space.map { state.model.agentTabGroups(in: $0, ask: ohm?.intelligence?.ask) } ?? []
                : []
            let motion = OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion)
            HStack(spacing: 0) {
                ZStack { if let editor { editor } else { BrowserLocationButton(model: state.model) } }
                    .frame(maxWidth: .infinity).frame(height: 36).animation(nil, value: editor != nil)
                if let space, !agents.isEmpty {
                    OrbitAgentTabsButton(groups: agents, space: space, model: state.model)
                        .transition(.opacity)
                }
            }
            .animation(motion, value: agents.isEmpty)
            .frame(maxWidth: .infinity).frame(height: 36).clipShape(Capsule())
            .modifier(OrbitTabStripSurface(isShown: true))
            .modifier(BrowserToolbarGlide(isSliding: state.isAskSliding))
        }
    }
}

/// Brings an item to the width the toolbar has just given it along with a pane that slides.
private struct BrowserToolbarGlide: ViewModifier {
    let isSliding: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content.frame(width: proxy.size.width, height: proxy.size.height)
                .animation(
                    isSliding ? OhmMotion.resolved(OhmMotion.pane, reduceMotion: reduceMotion) : nil,
                    value: proxy.size.width)
        }
    }
}

/// Holds the address field to state widths so tab changes never trigger toolbar layout.
final class BrowserToolbarLocationHost: BrowserToolbarHost<
    ModifiedContent<BrowserToolbarLocation, BrowserToolbarContext>
>
{
    /// The field as it was when a pane started to slide, and when it gets to where the pane leaves it.
    private var glide: (start: CGRect, end: CFTimeInterval)?
    private lazy var narrowest = widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
    private lazy var widest = widthAnchor.constraint(lessThanOrEqualToConstant: 0)

    convenience init(state: BrowserToolbarState) {
        self.init(
            rootView: ModifiedContent(
                content: BrowserToolbarLocation(state: state), modifier: BrowserToolbarContext(state: state)))
        sizingOptions = []
        fit(state.locationWidths)
        NSLayoutConstraint.activate([narrowest, widest, heightAnchor.constraint(equalToConstant: 36)])
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
        guard let superview else { return }
        superview.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(itemMoved), name: NSView.frameDidChangeNotification, object: superview)
    }

    /// Has the field glide to wherever the toolbar places it next, for a pane that starts to slide. A strip of tabs
    /// has all the room there is, and glides within it.
    func startGlide() {
        guard narrowest.constant == widest.constant, let layer = superview?.layer else { return }
        glide = ((layer.presentation() ?? layer).frame, CACurrentMediaTime() + OhmMotion.paneDuration)
    }

    /// Starts the field from where it shows, within the item. What it holds takes its new width from its leading edge.
    @objc private func itemMoved() {
        guard let glide, let item = superview, let layer, let shown = item.layer?.presentation() else { return }
        let duration = glide.end - CACurrentMediaTime()
        guard duration > 0, abs(item.frame.minX - glide.start.minX) >= 1 else { return }
        // The toolbar brings an item that kept its center to its new place itself, over many more moves.
        if abs(item.frame.midX - glide.start.midX) < 1 { self.glide = nil }
        let offset = (layer.presentation()?.position.x ?? layer.position.x) - layer.position.x
        let move = CABasicAnimation(keyPath: "position.x")
        move.isAdditive = true
        let isMirrored = userInterfaceLayoutDirection == .rightToLeft
        let distance =
            isMirrored ? shown.frame.maxX - item.frame.maxX : shown.frame.minX - item.frame.minX
        move.fromValue = distance + offset
        move.toValue = 0
        move.duration = duration
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(move, forKey: "glide")
    }

    func fit(_ widths: ClosedRange<CGFloat>) {
        if narrowest.constant != widths.lowerBound { narrowest.constant = widths.lowerBound }
        if widest.constant != widths.upperBound { widest.constant = widths.upperBound }
    }
}

struct BrowserLayoutPicker: View {
    @Binding var layout: BrowserTabLayout
    var body: some View {
        Picker("Tab Layout", systemImage: "macwindow", selection: $layout) {
            ForEach(BrowserTabLayout.all) { style in Label(style.title, systemImage: style.symbol).tag(style) }
        }
    }
}

/// What an address at rest shows for the window's tab: the core's published host, or what stands in for it.
@MainActor
struct BrowserLocationLabel {
    // MARK: - Variables

    let model: BrowserRootModel
    let tab: TabStateModel?
    let page: BrowserPage?
    let location: String
    let text: String
    let isPlaceholder: Bool
    private let isLocked: Bool
    private let isAsk: Bool
    private let isPrivate: Bool
    private let inTab: Bool

    // MARK: - Initializers

    /// - Parameter inTab: Whether it lies in a tab of the strip rather than in a field of its own.
    init(model: BrowserRootModel, inTab: Bool = false) {
        self.model = model
        self.inTab = inTab
        isLocked = model.selectedSpaceIsLocked
        isAsk = model.isShowingAskSurface
        isPrivate = model.browser.isPrivateBrowsing
        tab = isLocked ? nil : model.browser.shownTab
        let showsPage = tab?.surface.showsPage == true
        page = showsPage ? model.pages.activePage : nil
        location = isLocked ? "" : model.pages.shownAddress
        isPlaceholder =
            location.isEmpty && !isAsk && (!inTab || tab?.nativeView == nil || tab?.surface == .startPage)
        text =
            if isLocked {
                String(localized: "Locked")
            } else if isAsk {
                AgentTerminology.shared.title
            } else if location.isEmpty {
                if inTab, let view = tab?.nativeView, tab?.surface != .startPage {
                    String(localized: view.title)
                } else {
                    isPrivate
                        ? String(localized: "Private Browsing") : String(localized: "Search or enter website name")
                }
            } else if location.hasPrefix("data:") {
                // Its address is the page itself, and its title is the page's own word for where it is.
                String(localized: "Local Page")
            } else {
                BrowserAddressPresentation.publishedHost(page?.live.displayAddress, spelling: page?.live.address)
                    ?? BrowserAddressPresentation(location).domain
            }
    }

    // MARK: - Actions - Presentation

    @ViewBuilder var icon: some View {
        if isAsk {
            Image(systemName: "sparkles")
        } else if inTab || !isPrivate, let tab,
            !location.isEmpty || (inTab && !isPlaceholder && tab.nativeView != nil)
        {
            OrbitTabFaviconView(tab: tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
        } else if isPrivate {
            Image(systemName: "hand.raised.fill")
        } else if location.isEmpty {
            Image(systemName: isLocked ? "lock.fill" : "magnifyingglass")
                .font(.system(size: 12, weight: .medium)).frame(width: OrbitSidebarMetrics.iconSize)
        }
    }
}

/// An address at rest, as the core publishes its host.
struct BrowserLocationButton: View {
    // MARK: - Variables

    let model: BrowserRootModel
    @State private var isRoomy = true

    // MARK: - Body

    var body: some View {
        let label = BrowserLocationLabel(model: model)
        let page = label.page
        HStack(spacing: 4) {
            Button {
                model.chrome.openLocation(label.location)
            } label: {
                HStack(spacing: 5) {
                    label.icon
                    let weight: NSFont.Weight = label.isPlaceholder ? .medium : .regular
                    OrbitFadingTitle(text: label.text, font: .systemFont(ofSize: 13, weight: weight))
                }
                .font(label.isPlaceholder ? .system(size: 13, weight: .medium) : .body)
                .foregroundStyle(label.isPlaceholder ? .secondary : .primary)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: label.isPlaceholder ? .leading : .center)
                .contentShape(Rectangle())
            }
            .padding(.leading, page != nil && isRoomy ? 26 : 0)
            .accessibilityLabel("Smart Search Field").accessibilityValue(label.text)
            .modifier(BrowserLocationMenu(model: model))
            if let page {
                BrowserFieldEngineIndicator(page: page, isRoomy: isRoomy)
                BrowserTranslationButton(page: page)
            }
            if page != nil {
                BrowserReloadButton(model: model)
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 8)
        .onGeometryChange(for: Bool.self) {
            $0.size.width >= 240
        } action: {
            if isRoomy != $0 { isRoomy = $0 }
        }
        .onHover { if $0 { Task { await OrbitAddressPasteboard.shared.detect() } } }
        .overlay(alignment: .bottomLeading) {
            BrowserLoadingBar(page: page).frame(height: 2).padding(.horizontal, 10)
        }
        .disabled(model.selectedSpaceIsLocked)
    }
}

/// The engine a page runs in where it isn't the usual one, by its name or, in a narrow field, by its initial.
struct BrowserFieldEngineIndicator: View {
    let page: BrowserPage
    let isRoomy: Bool

    var body: some View {
        if isRoomy {
            BrowserEngineIndicator(page: page)
        } else if let engine = page.corePage.unusualEngine {
            Menu {
                BrowserEngineMenuRows(page: page).labelStyle(.titleAndIcon)
            } label: {
                Text(String(localized: engine.title).prefix(1)).font(.caption.bold())
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(BrowserFieldButtonStyle())
            .accessibilityLabel(Text(engine.pageDescription)).help(engine.pageDescription)
        }
    }
}

/// The field's own menu, where it isn't part of a tab's.
struct BrowserLocationMenu: ViewModifier {
    let model: BrowserRootModel

    func body(content: Content) -> some View {
        content.contextMenu {
            Group {
                BrowserLocationMenuItems(model: model)
                if !model.selectedSpaceIsLocked { Divider() }
                BrowserToolbarMenuItems()
            }
            .labelStyle(.titleAndIcon)
        }
    }
}

/// What the address field's menu does with what is copied and with the page.
struct BrowserLocationMenuItems: View {
    // MARK: - Variables

    let model: BrowserRootModel
    /// Whether they follow a tab's own items, some of which they share. The page's then lie in a menu of theirs.
    let isInTabMenu: Bool
    private let target: BrowserPageMenuTarget
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.layoutDirection) private var layoutDirection

    private var page: BrowserPage? {
        model.browser.shownTab?.surface.showsPage == true ? model.pages.activePage : nil
    }

    // MARK: - Initializers

    init(
        model: BrowserRootModel, tab: BrowserTabRuntimeAssignment? = nil, isInTabMenu: Bool = false
    ) {
        self.model = model
        self.isInTabMenu = isInTabMenu
        target = BrowserPageMenuTarget(model: model, tab: tab)
    }

    // MARK: - Body

    var body: some View {
        if target.isCurrent {
            Group {
                BrowserPasteAndGoButton(model: model, target: target)
                if isInTabMenu {
                    Menu("Page Menu", systemImage: "slider.horizontal.3") {
                        pageItems.labelStyle(.titleAndIcon)
                    }
                } else {
                    Divider()
                    pageItems
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    @ViewBuilder
    private var pageItems: some View {
        let actions = model.commandActions(windows: windows, layoutDirection: layoutDirection)
        Group {
            if actions.hasCommandPage {
                if actions.canPerform(.toggleReaderMode), let reader = page?.readerModeState {
                    Button(
                        String(localized: reader.actionTitle),
                        systemImage: ShortcutCommand.toggleReaderMode.symbol
                    ) { target.run { actions.perform(.toggleReaderMode) } }
                    if reader.isActive { BrowserReaderAppearanceMenu(run: target.run) }
                }
                Button("Copy Link", systemImage: "link") { target.run(actions.copyPageLink) }
                Button("Share…", systemImage: "square.and.arrow.up") {
                    target.run { actions.perform(.sharePage) }
                }
                if actions.commandPageSupports(.find) {
                    Button("Find on Page", systemImage: "magnifyingglass") { target.run(actions.presentFind) }
                }
                if let page, !page.readerModeState.isActive {
                    BrowserTranslationMenuItem(translation: page.translation, run: target.run)
                }
                Divider()
            }
            if actions.canZoom {
                Button("Zoom In", systemImage: "plus.magnifyingglass") { target.run(actions.zoomIn) }
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { target.run(actions.zoomOut) }
                let zoom = actions.commandPage?.pageZoom ?? actions.defaultZoom
                Button("Actual Size", systemImage: "1.magnifyingglass") { target.run(actions.resetZoom) }
                    .badge(
                        zoom.matchesPageZoom(actions.defaultZoom) ? nil : Text(verbatim: zoom.pageZoomPercentage))
                Divider()
            }
            Button("Settings…", systemImage: "gearshape") {
                target.run {
                    guard let space = model.browser.shownSpace else { return }
                    windows?.openSettings(
                        .general, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
                }
            }
        }
    }
}

/// Opens what is copied from an address at rest, without editing it first.
private struct BrowserPasteAndGoButton: View {
    let model: BrowserRootModel
    let target: BrowserPageMenuTarget
    var body: some View {
        let pasteboard = OrbitAddressPasteboard.shared
        Button(pasteboard.title, systemImage: OrbitAddressPasteboard.symbol) {
            guard target.isCurrent, let text = pasteboard.text else { return }
            model.chrome.dismissCommandPalette()
            OrbitPaletteNavigationAction.openAddress(text).execute(
                in: model, opening: .chosen(by: NSEvent.modifierFlags, opensInNewTab: false))
        }
        .labelStyle(.titleAndIcon).disabled(!pasteboard.hasText)
    }
}

struct BrowserHistoryDirection: Sendable {
    // MARK: - Static Variables

    static let back = Self(
        title: String(localized: "Back"), symbol: "chevron.left", canNavigate: { $0.canGoBack },
        history: { $0.backHistory }, navigate: { $0.goBack() }, navigateToItem: { $0.goBack(to: $1) })
    static let forward = Self(
        title: String(localized: "Forward"), symbol: "chevron.right", canNavigate: { $0.canGoForward },
        history: { $0.forwardHistory }, navigate: { $0.goForward() }, navigateToItem: { $0.goForward(to: $1) })

    // MARK: - Variables

    let title: String
    let symbol: String
    let canNavigate: @MainActor @Sendable (BrowserPagePool) -> Bool
    let history: @MainActor @Sendable (BrowserPagePool) -> [BrowserNavigationHistoryItem]
    let navigate: @MainActor @Sendable (BrowserPagePool) -> Void
    let navigateToItem: @MainActor @Sendable (BrowserPagePool, BrowserNavigationHistoryItem) -> Void
}

struct BrowserHistoryMenu: View {
    let model: BrowserRootModel
    let direction: BrowserHistoryDirection
    private var canNavigate: Bool { !model.selectedSpaceIsLocked && direction.canNavigate(model.pages) }

    @State private var keptIcons: [String: NSImage] = [:]
    @State private var menuOpenRevision = 0

    private var historyHosts: Set<String> {
        guard canNavigate, !model.browser.isPrivateBrowsing else { return [] }
        return Set(direction.history(model.pages).compactMap { $0.url.host() })
    }

    /// Match only icons this Space already holds. Scan its tabs once for the whole menu.
    private func cachedIcons(for items: [BrowserNavigationHistoryItem]) -> [String: NSImage] {
        guard let space = model.browser.shownSpace else { return [:] }
        var remaining = Set(items.compactMap { $0.url.host() })
        var found = model.browser.isPrivateBrowsing ? [:] : keptIcons
        func include(_ address: String?, id: UUID) {
            guard let address, let host = URL(string: address)?.host(), remaining.contains(host),
                let icon = model.browser.core.state.favicons.icon(of: id),
                let image = OrbitFaviconCache.shared.image(for: icon)
            else { return }
            found[host] = image
            remaining.remove(host)
        }
        for tab in space.tabs.models {
            if remaining.isEmpty { return found }
            include(tab.url, id: tab.id)
        }
        for entry in space.archive.entries {
            if remaining.isEmpty { break }
            include(entry.tab.url, id: entry.tab.id)
        }
        return found
    }

    var body: some View {
        Menu {
            if canNavigate, let page = model.pages.activePage {
                let items = direction.history(model.pages)
                let icons = cachedIcons(for: items)
                ForEach(items) { item in
                    Button {
                        guard canNavigate, model.pages.activePage === page,
                            direction.history(model.pages).contains(item)
                        else { return }
                        model.chrome.dismissCommandPalette()
                        direction.navigateToItem(model.pages, item)
                    } label: {
                        Label {
                            Text(verbatim: item.title)
                        } icon: {
                            if let host = item.url.host(), let icon = icons[host] {
                                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                            } else {
                                Image(systemName: "globe")
                            }
                        }
                    }
                    .help(item.url.absoluteString)
                }
                .labelStyle(.titleAndIcon)
                Divider()
                Button("Show History", systemImage: "clock", action: model.chrome.showHistory)
                    .labelStyle(.titleAndIcon)
            }
        } label: {
            Label(direction.title, systemImage: direction.symbol)
        } primaryAction: {
            guard canNavigate else { return }
            model.chrome.dismissCommandPalette()
            direction.navigate(model.pages)
        }
        .disabled(!canNavigate).help(direction.title)
        .onAppear { menuOpenRevision &+= 1 }
        .task(id: menuOpenRevision) {
            let hosts = historyHosts
            guard !hosts.isEmpty else {
                if !keptIcons.isEmpty { keptIcons = [:] }
                return
            }
            var updated = keptIcons.filter { hosts.contains($0.key) }
            var changed = updated.count != keptIcons.count
            for host in hosts where updated[host] == nil {
                guard let data = await BrowserSiteIconStore.shared.keptIcon(of: host) else { continue }
                guard !Task.isCancelled else { return }
                let image = await Task.detached(priority: .utility) { NSImage(data: data) }.value
                guard !Task.isCancelled else { return }
                if let image {
                    updated[host] = image
                    changed = true
                }
            }
            if changed { keptIcons = updated }
        }
    }
}

extension BrowserTabIconAccent {
    var toolbarScheme: ColorScheme {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return (0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)) < 0.179 ? .dark : .light
    }
}

/// What the menus of the toolbar, its buttons and the tabs in it end with.
struct BrowserToolbarMenuItems: View {
    @AppStorage(BrowserTabLayout.storageKey) private var layout = BrowserTabLayout.standard

    var body: some View {
        Group {
            BrowserLayoutPicker(layout: BrowserTabLayout.selection(for: $layout))
            Button("Customize Toolbar…", systemImage: "rectangle.topthird.inset.filled") {
                NSApp.keyWindow?.runToolbarCustomizationPalette(nil)
            }
        }
        .labelStyle(.titleAndIcon)
    }
}
