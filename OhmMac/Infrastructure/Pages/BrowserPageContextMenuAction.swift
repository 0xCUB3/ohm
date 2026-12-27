import AppKit
import Foundation
import OhmPageProbe
import WebKit

/// Ohm-owned actions placed around an engine's page context menu.
struct BrowserPageContextMenuAction {
    // MARK: - Types

    enum Kind: Equatable {
        case search
        case askAboutSelection
        case peek
        case split
        case space(UUID)
        case quickWindow
        case askAboutElement
        case blockElement
        case toggleAdBlocker
    }

    enum Placement: Equatable {
        case leading
        case spaces
        case trailing
    }

    /// Runs the row on the page; Mini Windows and Peeks have no navigation context.
    typealias Perform = @MainActor (BrowserPage, BrowserPageNavigationContext?, BrowserTabRuntimeAssignment?) -> Bool

    // MARK: - Variables

    let kind: Kind
    let placement: Placement
    let title: String
    let symbolName: String
    let linkURL: URL?
    let selectionText: String?
    var space: BrowserSpaceIdentity?
    let perform: Perform

    // MARK: - Initializers

    init(
        kind: Kind, placement: Placement = .leading, title: String, symbolName: String, linkURL: URL?,
        selectionText: String?, space: BrowserSpaceIdentity? = nil, perform: @escaping Perform
    ) {
        self.kind = kind
        self.placement = placement
        self.title = title
        self.symbolName = symbolName
        self.linkURL = linkURL
        self.selectionText = selectionText
        self.space = space
        self.perform = perform
    }

    // MARK: - Actions - Rows

    @MainActor static func space(_ space: SpaceModel, opening linkURL: URL) -> BrowserPageContextMenuAction {
        let id = space.id
        return .init(
            kind: .space(id), placement: .spaces, title: space.settings.name, symbolName: "square.stack.3d.up",
            linkURL: linkURL, selectionText: nil, space: space.identity
        ) { page, _, source in
            guard let source,
                let target = page.linkDestinationHost.otherSpaces(from: source).first(where: { $0.id == id })
            else { return false }
            return page.openInQuickWindow(linkURL, in: target)
        }
    }

    static func quickWindow(_ linkURL: URL) -> BrowserPageContextMenuAction {
        .init(
            kind: .quickWindow, title: String(localized: "Open Link in Mini Window"),
            symbolName: "macwindow.badge.plus", linkURL: linkURL, selectionText: nil
        ) { page, _, _ in page.openInQuickWindow(linkURL) }
    }

    static func peek(_ linkURL: URL) -> BrowserPageContextMenuAction {
        .init(
            kind: .peek, title: String(localized: "Open Link in Peek"), symbolName: "rectangle.on.rectangle",
            linkURL: linkURL, selectionText: nil
        ) { page, context, _ in
            guard let context else { return false }
            page.openPeek(
                BrowserPeekRequest(
                    url: linkURL, sourceTabID: context.tabID, sourceTitle: context.title,
                    spaceAssignment: context.assignment, trigger: .contextMenu))
            return true
        }
    }

    static func split(_ linkURL: URL) -> BrowserPageContextMenuAction {
        .init(
            kind: .split, title: String(localized: "Open Link in Split View"), symbolName: "rectangle.split.2x1",
            linkURL: linkURL, selectionText: nil
        ) { page, _, _ in
            page.openLinkInSplitView(linkURL)
            return true
        }
    }

    /// Asks about the element at `point`, where the menu opened.
    static func askAboutElement(at point: CGPoint?) -> BrowserPageContextMenuAction {
        .init(
            kind: .askAboutElement, placement: .trailing, title: String(localized: "Ask About Element"),
            symbolName: "scope", linkURL: nil, selectionText: nil
        ) { page, context, _ in
            page.comeForwardForAsk(from: context)
            page.askAboutElement(at: point)
            return true
        }
    }

    static func askAboutSelection(_ selectionText: String) -> BrowserPageContextMenuAction {
        .init(
            kind: .askAboutSelection, title: String(localized: "Ask About Selection"), symbolName: "sparkles",
            linkURL: nil, selectionText: selectionText
        ) { page, context, _ in
            page.comeForwardForAsk(from: context)
            page.askAboutSelection()
            return true
        }
    }

    static let blockElement = BrowserPageContextMenuAction(
        kind: .blockElement, placement: .trailing, title: String(localized: "Hide Elements"), symbolName: "eye.slash",
        linkURL: nil, selectionText: nil
    ) { page, _, _ in
        Task { await page.pickElementToBlock(fromContextMenu: true) }
        return true
    }

    @MainActor static func toggleAdBlocker(_ adBlockAction: OrbitAdBlockAction) -> BrowserPageContextMenuAction {
        .init(
            kind: .toggleAdBlocker, placement: .trailing, title: adBlockAction.title,
            symbolName: adBlockAction.systemImage, linkURL: nil, selectionText: nil
        ) { page, _, _ in
            guard let pages = page.host else { return false }
            return adBlockAction.perform(core: pages.browser.core, pages: pages, targetPage: page)
        }
    }

    static func search(_ selectionText: String, with engineTitle: String) -> BrowserPageContextMenuAction {
        .init(
            kind: .search, title: String(localized: "Search with \(engineTitle)"), symbolName: "magnifyingglass",
            linkURL: nil, selectionText: selectionText
        ) { page, context, source in
            guard let context, let source,
                let search = page.linkDestinationHost.selectionSearch(for: selectionText, from: source)
            else { return false }
            return page.linkDestinationHost.openLink(search.url, from: source, in: context.assignment)
        }
    }
}

/// Inserts Ohm's rows into an engine's `NSMenu` and guards execution to the originating window.
@MainActor
struct BrowserPageContextMenu {
    // MARK: - Types

    @MainActor
    private final class Row: NSObject {
        let action: BrowserPageContextMenuAction
        weak var host: BrowserPage?
        weak var view: NSView?
        let windowNumber: Int?

        init(_ action: BrowserPageContextMenuAction, host: BrowserPage, view: NSView) {
            self.action = action
            self.host = host
            self.view = view
            windowNumber = view.window?.windowNumber
        }

        /// Explicit ObjC selector so `#selector` does not collide with `NSObject.perform(_:)`.
        @objc(runContextMenuRow:) func run(_ sender: NSMenuItem) {
            Task { @MainActor in
                guard let view, view.window?.windowNumber == windowNumber else { return }
                host?.performContextMenuAction(action)
            }
        }
    }

    // MARK: - Variables

    let actions: [BrowserPageContextMenuAction]
    let host: BrowserPage
    let view: NSView

    // MARK: - Actions - Menu

    func insert(into menu: NSMenu, leading newTab: NSMenuItem? = nil) {
        var items: [NSMenuItem] = []
        var trailing: [NSMenuItem] = []
        if let newTab, host.opensLinksInCurrentSpace, menu.index(of: newTab) >= 0 {
            menu.removeItem(newTab)
            if newTab.image == nil { newTab.image = Self.symbol("plus.square.on.square") }
            items.append(newTab)
        }
        var spaces: NSMenu?
        var previousSpace: BrowserPageContextMenuAction?
        // Chromium reports a selection without saying it is in a field, where alone an engine offers Paste.
        let isInField = menu.items.contains { $0.keyEquivalent == "v" && $0.keyEquivalentModifierMask == .command }
        for action in actions where !(isInField && action.kind == .askAboutSelection) {
            switch action.placement {
            case .trailing:
                trailing.append(item(for: action))
            case .leading:
                items.append(item(for: action))
            case .spaces:
                if spaces == nil {
                    let group = NSMenuItem(title: String(localized: "Open Link in"), action: nil, keyEquivalent: "")
                    group.image = Self.symbol("square.stack.3d.up")
                    group.submenu = NSMenu()
                    spaces = group.submenu
                    items.append(group)
                }
                if let previousSpace, action.space?.profileID != previousSpace.space?.profileID {
                    spaces?.addItem(.separator())
                }
                spaces?.addItem(item(for: action))
                previousSpace = action
            }
        }
        for (index, item) in items.enumerated() { menu.insertItem(item, at: index) }
        if !items.isEmpty, menu.items.count > items.count { menu.insertItem(.separator(), at: items.count) }
        if !trailing.isEmpty, menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        for item in trailing { menu.addItem(item) }
        removeStraySeparators(from: menu)
    }

    private func removeStraySeparators(from menu: NSMenu) {
        var previousIsSeparator = true
        for item in menu.items {
            if item.isSeparatorItem, previousIsSeparator {
                menu.removeItem(item)
            } else {
                previousIsSeparator = item.isSeparatorItem
            }
        }
        if let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }

    private func item(for action: BrowserPageContextMenuAction) -> NSMenuItem {
        let row = Row(action, host: host, view: view)
        let item = NSMenuItem(title: action.title, action: #selector(Row.run(_:)), keyEquivalent: "")
        item.target = row
        item.representedObject = row
        item.image = Self.symbol(action.space?.symbol ?? action.symbolName)
        return item
    }

    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
}

extension BrowserPage {
    func contextMenuActions(
        linkURL: URL?, selectionText: String?, isEditable: Bool = false
    ) -> [BrowserPageContextMenuAction] {
        guard let context = linkNavigationContext else {
            guard let linkURL, ExternalWebLink.accepts(linkURL) else { return [] }
            return [.quickWindow(linkURL)]
        }
        let source = assignment(for: context)
        var actions: [BrowserPageContextMenuAction] = []
        if let linkURL, ExternalWebLink.accepts(linkURL), linkDestinationHost.canOpenLink(from: source) {
            actions.append(.peek(linkURL))
            if splitLinkHost.canOpenLink(context.tabID, context.assignment) { actions.append(.split(linkURL)) }
            actions.append(.quickWindow(linkURL))
            for space in linkDestinationHost.otherSpaces(from: source) {
                actions.append(.space(space, opening: linkURL))
            }
        }
        if let selectionText, let search = linkDestinationHost.selectionSearch(for: selectionText, from: source) {
            actions.append(.search(selectionText, with: search.engineTitle))
        }
        if let selectionText, !isEditable, isOpenToAsk, !selectionText.allSatisfy(\.isWhitespace) {
            actions.append(.askAboutSelection(selectionText))
        }
        if offersElementToAsk(in: context) { actions.append(.askAboutElement(at: pointerOnPage)) }
        if canPickElementToBlock { actions.append(.blockElement) }
        if let adBlockerAction = adBlockerContextMenuAction(for: context.spaceID) { actions.append(adBlockerAction) }
        return actions
    }

    /// Page-scoped context menu rows that do not require a fresh link/selection capture.
    func pageOnlyContextMenuActions() -> [BrowserPageContextMenuAction] {
        guard let context = linkNavigationContext else { return [] }
        let asking =
            offersElementToAsk(in: context) ? [BrowserPageContextMenuAction.askAboutElement(at: pointerOnPage)] : []
        return asking + [adBlockerContextMenuAction(for: context.spaceID)].compactMap(\.self)
    }

    /// Shows the page's tab, whose window hands what the person asks about to Ask.
    fileprivate func comeForwardForAsk(from context: BrowserPageNavigationContext?) {
        guard let context, let pages = host, pages.activePage !== self else { return }
        pages.browser.selectTab(context.tabID)
        pages.select()
    }

    private func assignment(for context: BrowserPageNavigationContext) -> BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(
            tabID: context.tabID, spaceID: context.spaceID, profileID: context.assignment.profileID)
    }

    private func adBlockerContextMenuAction(for spaceID: UUID) -> BrowserPageContextMenuAction? {
        guard let pages = host,
            let action = OrbitAdBlockAction(
                core: pages.browser.core, spaceID: spaceID, url: live.documentURL ?? live.displayURL)
        else { return nil }
        return .toggleAdBlocker(action)
    }

    /// A page someone is building is asked about by its elements: a local dev page, or any while the chat has a folder.
    private func offersElementToAsk(in context: BrowserPageNavigationContext) -> Bool {
        offersElements
            && (PageDevToolsScript.isLoopbackDevOrigin(live.documentURL ?? live.displayURL)
                || Self.askFolder(context.spaceID) != nil)
    }

    /// Where the pointer is on the page, in its own points before a pinch, or nil when it is elsewhere.
    private var pointerOnPage: CGPoint? {
        guard let window = nativeView.window, pageZoom > 0 else { return nil }
        let place = window.mouseLocationOutsideOfEventStream
        // Docked developer tools lie under the engine's own view, which shows the page.
        let shown = nativeView.subviews.last { $0.frame.contains(nativeView.convert(place, from: nil)) }
        let view: NSView = webKitView ?? shown ?? nativeView
        let point = view.convert(place, from: nil)
        guard view.bounds.contains(point) else { return nil }
        let top = view.isFlipped ? point.y : view.bounds.height - point.y
        return CGPoint(x: (point.x - contentOrigin.x) / pageZoom, y: (top - contentOrigin.y) / pageZoom)
    }

    private var canPickElementToBlock: Bool {
        cosmeticFilters?.blocksContent == true && pageEngine.registration.supports(.contentBlocking)
            && live.displayURL?.webScheme != nil
    }

    @discardableResult
    func performContextMenuAction(_ action: BrowserPageContextMenuAction) -> Bool {
        guard
            contextMenuActions(linkURL: action.linkURL, selectionText: action.selectionText)
                .contains(where: { $0.kind == action.kind })
        else { return false }
        let context = linkNavigationContext
        return action.perform(self, context, context.map(assignment(for:)))
    }
}
