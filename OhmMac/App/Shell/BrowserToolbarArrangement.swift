import AppKit

/// Keeps the toolbar as the person arranged it, in every window. AppKit
/// would keep an arrangement for toolbars sharing an identifier, but it adds
/// to each what is added to one and raises when a toolbar already has it, as
/// SwiftUI's own updates make happen, and SwiftUI starts each toolbar over.
/// So each window's toolbar has an identifier of its own, and its items ask
/// here whether they start out hidden.
///
/// While Ask is open beside the page, the toolbar divides where Ask begins:
/// the person's items stay above the page, and Ask's own, with the button that
/// closes it, sit above Ask. The items are only moved, never declared anew,
/// since SwiftUI starts the toolbar over for that.
@MainActor
final class BrowserToolbarArrangement: NSObject {
    // MARK: - Static Variables

    private static let hiddenKey = "ohm.toolbar.hiddenItems"
    /// The items in the order the person left them, spaces included.
    private static let orderKey = "ohm.toolbar.order"
    /// Posted by a window whose extension icons the person added or removed in the palette.
    static let extensionsChanged = Notification.Name("ohm.toolbar.extensionsChanged")
    /// The items an extension's icon goes in front of.
    private static let location = NSToolbarItem.Identifier("location")
    private static let divider = NSToolbarItem.Identifier.inspectorTrackingSeparator.rawValue
    private static let trailingItems = ["downloads", "share", "activity", "askTab", "ask", "newTab", divider]
    /// Ask's own items, which only show above it.
    static let askItems = ["ask.history", "ask.new", "ask.more"]
    private static let askToggle = "ask"
    private static let arrangements = NSMapTable<NSWindow, BrowserToolbarArrangement>.weakToWeakObjects()

    // MARK: - Variables

    private weak var window: NSWindow?
    private let key: String
    private let defaults: UserDefaults
    /// What the toolbar showed when the customization palette opened.
    private var orderBefore: [String]?
    /// The latest order the palette made. SwiftUI puts its spaces back as the palette closes, before
    /// AppKit says it did.
    private var orderDuring: [String]?
    private var isSettling = false
    private var isArranging = false
    private var showsAsk = false
    /// The person's items when the toolbar last came to rest.
    private var known: [String] = []
    /// How many items left the toolbar since then.
    private var removals = 0
    private var resting: Task<Void, Never>?
    private var centering: (toolbar: NSToolbar, observation: NSKeyValueObservation)?

    /// The person's items in order, wherever Ask has them now.
    private var order: [String] {
        Self.order(
            of: window?.toolbar?.items.map(\.itemIdentifier.rawValue) ?? [],
            keeping: defaults.stringArray(forKey: Self.orderKey) ?? known)
    }

    // MARK: - Initializers

    init(of window: NSWindow, identifiedBy windowID: UUID, defaults: UserDefaults = .standard) {
        self.window = window
        self.defaults = defaults
        key = "NSToolbar Configuration " + Self.identifier(for: windowID)
        super.init()
        Self.arrangements.setObject(self, forKey: window)
        let center = NotificationCenter.default
        // The customization palette is a sheet.
        center.addObserver(self, selector: #selector(began), name: NSWindow.willBeginSheetNotification, object: window)
        center.addObserver(self, selector: #selector(ended), name: NSWindow.didEndSheetNotification, object: window)
        center.addObserver(self, selector: #selector(end), name: NSApplication.willTerminateNotification, object: nil)
        // SwiftUI fills its toolbar after the window opens, and again as items come and go.
        for name in [NSToolbar.willAddItemNotification, NSToolbar.didRemoveItemNotification] {
            center.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
    }

    // MARK: - Actions

    /// Items came or went: by the person dragging one with Command held, or by SwiftUI.
    @objc private func changed(_ notification: Notification) {
        guard let toolbar = notification.object as? NSToolbar, toolbar === window?.toolbar else { return }
        guard orderBefore == nil else {
            guard toolbar.customizationPaletteIsRunning else { return }
            // The toolbar has the item only after this.
            Task { if orderBefore != nil, toolbar.customizationPaletteIsRunning { orderDuring = order } }
            return
        }
        guard !isArranging else { return }
        if notification.name == NSToolbar.didRemoveItemNotification { removals += 1 }
        rest()
        guard !isSettling else { return }
        let isDragged =
            NSApp.currentEvent.map { event in
                event.modifierFlags.contains(.command)
                    && [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type)
            } ?? false
        isSettling = true
        guard isDragged else { return arrangeBeforeDrawing() }
        Task {
            // A move takes the item out and puts it back.
            try? await Task.sleep(for: .milliseconds(300))
            defaults.set(order, forKey: Self.orderKey)
            isSettling = false
        }
    }

    /// Puts the items in place once whatever changes them now is done, and before the window draws them:
    /// Core Animation commits as the run loop goes to sleep, at 2,000,000.
    private func arrangeBeforeDrawing() {
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 1_999_000
        ) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.arrange()
                if let toolbar = self.window?.toolbar { self.center(in: toolbar) }
                self.isSettling = false
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// Notices, once the toolbar is quiet, an item the person took out by dragging it away or from its menu.
    /// SwiftUI takes out many at once and puts them back.
    private func rest() {
        resting?.cancel()
        resting = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let toolbar = window?.toolbar, orderBefore == nil else { return }
            let before = known
            let removals = removals
            known = order
            self.removals = 0
            guard removals == 1, let gone = Set(before).subtracting(known).first(where: { !Self.isSpace($0) }),
                toolbar.delegate?.toolbarAllowedItemIdentifiers?(toolbar).contains(.init(gone)) == true
            else { return }
            record(removing: [gone], adding: [])
        }
    }

    /// Opens or closes the part of `window`'s toolbar that sits above Ask.
    static func setShowsAsk(_ shows: Bool, in window: NSWindow) {
        guard let arrangement = arrangements.object(forKey: window), arrangement.showsAsk != shows else { return }
        if shows, arrangement.known.isEmpty { arrangement.known = arrangement.order }
        arrangement.showsAsk = shows
        arrangement.arrangeBeforeDrawing()
    }

    /// Keeps the address field in the middle of the page, where there is room. SwiftUI clears what a
    /// toolbar centers each time it updates one.
    private func center(in toolbar: NSToolbar) {
        guard centering?.toolbar !== toolbar else { return }
        let observation = toolbar.observe(\.centeredItemIdentifiers, options: .initial) { toolbar, _ in
            MainActor.assumeIsolated {
                guard toolbar.centeredItemIdentifiers != [Self.location] else { return }
                toolbar.centeredItemIdentifiers = [Self.location]
            }
        }
        centering = (toolbar, observation)
    }

    /// Puts the items where the person left them.
    private func arrange() {
        guard let toolbar = window?.toolbar, !toolbar.customizationPaletteIsRunning,
            toolbar.items.contains(where: { $0.itemIdentifier == Self.location })
        else { return }
        let order = Self.target(
            for: defaults.stringArray(forKey: Self.orderKey) ?? order,
            holding: toolbar.items.map(\.itemIdentifier.rawValue))
        let allowed = toolbar.delegate?.toolbarAllowedItemIdentifiers?(toolbar).map(\.rawValue) ?? []
        let target = (showsAsk ? Self.dividing(order) : order).filter { name in
            !Self.askItems.contains(name) || allowed.contains(name)
                || toolbar.items.contains { $0.itemIdentifier.rawValue == name }
        }
        isArranging = true
        defer { isArranging = false }
        for (place, name) in target.enumerated() {
            let items = toolbar.items
            guard place >= items.count || items[place].itemIdentifier.rawValue != name else { continue }
            if let index = items.indices.dropFirst(place).first(where: { items[$0].itemIdentifier.rawValue == name }) {
                toolbar.removeItem(at: index)
            }
            toolbar.insertItem(withItemIdentifier: .init(name), at: place)
        }
        for index in toolbar.items.indices.dropFirst(target.count).reversed() { toolbar.removeItem(at: index) }
    }

    /// `order` for a toolbar that has `items`: without what is gone, and with what came since, such as a new
    /// extension's icon, in front of the buttons that end the toolbar.
    static func target(for order: [String], holding items: [String]) -> [String] {
        var target = order.filter { isSpace($0) || items.contains($0) }
        let added = items.filter { !isSpace($0) && !isAsk($0) && !order.contains($0) }
        let end = target.firstIndex { trailingItems.contains($0) } ?? target.count
        target.insert(contentsOf: added, at: end)
        return target
    }

    /// `order` with Ask open: its items after the divider, and the button that closes it at the far end.
    static func dividing(_ order: [String]) -> [String] {
        let toggle = order.contains(askToggle) ? [NSToolbarItem.Identifier.flexibleSpace.rawValue, askToggle] : []
        return order.filter { $0 != askToggle } + [divider] + askItems + toggle
    }

    /// The person's items among `items`, with those past the divider back where `order` has them.
    static func order(of items: [String], keeping order: [String]) -> [String] {
        guard let divide = items.firstIndex(of: divider) else { return items.filter { !isAsk($0) } }
        var result = items[..<divide].filter { !isAsk($0) }
        let beyond = items[divide...].filter { !isAsk($0) && !isSpace($0) }
        let kept = order.filter { isSpace($0) || items.contains($0) }
        if kept.filter({ !beyond.contains($0) }) == result { return kept }
        for item in beyond {
            let next = order.drop { $0 != item }.dropFirst().first { !isSpace($0) && result.contains($0) }
            result.insert(item, at: next.flatMap(result.firstIndex) ?? result.count)
        }
        return result
    }

    private static func isAsk(_ name: String) -> Bool { name == divider || askItems.contains(name) }

    private static func isSpace(_ name: String) -> Bool {
        [NSToolbarItem.Identifier.space, .flexibleSpace].map(\.rawValue).contains(name)
    }

    static func identifier(for windowID: UUID) -> String { "browser.\(windowID.uuidString)" }

    static func hides(_ item: String, in defaults: UserDefaults = .standard) -> Bool {
        defaults.stringArray(forKey: hiddenKey)?.contains(item) == true
    }

    @objc private func began() { orderBefore = order }

    @objc private func ended() {
        guard let orderBefore else { return }
        let order = orderDuring ?? orderBefore
        self.orderBefore = nil
        orderDuring = nil
        guard orderBefore != order else { return }
        defaults.set(order, forKey: Self.orderKey)
        // The palette still counts as open here.
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            arrange()
        }
        let before = Set(orderBefore)
        let after = Set(order)
        known = order
        record(removing: before.subtracting(after), adding: after.subtracting(before))
    }

    /// Keeps which items the person took out and put in.
    private func record(removing removed: Set<String>, adding added: Set<String>) {
        // An extension's record says whether its icon shows, not this list.
        let extensions = removed.union(added).filter { WebKitExtensionActions.Item.extensionID(of: $0) != nil }
        let hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? []).union(removed).subtracting(added)
        defaults.set(hidden.subtracting(extensions).filter { !Self.isSpace($0) }.sorted(), forKey: Self.hiddenKey)
        guard !extensions.isEmpty else { return }
        NotificationCenter.default.post(name: Self.extensionsChanged, object: window)
    }

    /// The extensions whose icons `window` shows.
    static func shownExtensions(in window: NSWindow) -> Set<String> {
        Set(
            (window.toolbar?.items ?? []).compactMap {
                WebKitExtensionActions.Item.extensionID(of: $0.itemIdentifier.rawValue)
            })
    }

    /// Adds and removes extension icons as their records say, which the menus and Settings change too.
    static func show(_ items: [WebKitExtensionActions.Item], in window: NSWindow) {
        guard let toolbar = window.toolbar, !toolbar.customizationPaletteIsRunning else { return }
        for item in items {
            let index = toolbar.items.firstIndex { $0.itemIdentifier.rawValue == item.id }
            if item.isPinned, index == nil {
                let end = toolbar.items.firstIndex { trailingItems.contains($0.itemIdentifier.rawValue) }
                toolbar.insertItem(withItemIdentifier: .init(item.id), at: end ?? toolbar.items.count)
            } else if !item.isPinned, let index {
                toolbar.removeItem(at: index)
            }
        }
    }

    /// Leaves nothing of AppKit's behind for the window, which closed or quits.
    @objc func end() {
        centering = nil
        resting?.cancel()
        NotificationCenter.default.removeObserver(self)
        defaults.removeObject(forKey: key)
    }
}
