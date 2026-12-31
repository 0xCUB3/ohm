import AppKit
import Observation

/// How the person arranged the toolbar, which every browser window shows. Each window's toolbar has an
/// identifier of its own and follows this, since AppKit would add to every toolbar sharing one what is
/// added to any of them, Ask's buttons included, and raises where a toolbar already has the item. Vertical tabs
/// have an arrangement of their own, so that arranging one layout leaves the others alone.
@Observable
@MainActor
final class BrowserToolbarArrangement {
    // MARK: - Static Variables

    static let shared = BrowserToolbarArrangement()
    static let sidebar = BrowserToolbarArrangement(key: "ohm.toolbar.sidebar", initial: sidebarInitial)

    private static let version = 3
    static let location = "location"
    static let askToggle = "ask"
    /// Transient update pill, injected only while Sparkle offers or stages an update and never saved in `order`.
    static let softwareUpdate = "update"
    /// Transient one-click Screen Share control, injected while paired Macs are reachable and never saved in `order`.
    static let viewScreen = "viewScreen"
    /// Ask's own items, which only show above it and are no part of the person's order.
    static let askItems = ["ask.history", "ask.new", askExpand, "ask.more"]
    /// Opens Ask's sidebar in a tab, as the pill does where it ends the toolbar.
    static let askExpand = "ask.expand"
    private static let askDivider = NSToolbarItem.Identifier.inspectorTrackingSeparator.rawValue
    /// What lies above a sidebar of tabs, up to its edge, and is no part of the person's order either.
    static let sidebarItems = ["sidebar.spaces", sidebarToggle, sidebarDivider]
    static let sidebarToggle = "sidebar"
    private static let sidebarDivider = NSToolbarItem.Identifier.sidebarTrackingSeparator.rawValue
    private static let space = NSToolbarItem.Identifier.space.rawValue
    private static let flexibleSpace = NSToolbarItem.Identifier.flexibleSpace.rawValue
    /// The items an extension's icon goes in front of.
    private static let closingItems = ["downloads", "share", "activity", "askTab", "newTab", askToggle]
    private static let items = ["spaces", "history", "blocking", location] + closingItems

    /// Where everything starts out. Each group sits in its own glass, as Safari's do, and the pill that opens
    /// Ask is at the end, above the edge Ask comes in from.
    static let initial = spaced(
        ["spaces", space, "history", space, "blocking", flexibleSpace, location, flexibleSpace]
            + closingItems.dropLast().filter { $0 != "askTab" } + [space, askToggle])
    /// The sidebar has the Spaces, downloads and new tabs, so the page's part starts with less.
    static let sidebarInitial = spaced(
        ["history", flexibleSpace, location, flexibleSpace, "share", space, askToggle])
    /// Where everything started out in earlier versions, for those who never changed it.
    private static let former = [
        ["downloads", "share", "activity", "askTab", askToggle, "newTab"],
        ["downloads", "share", "activity", "askTab", "newTab", space, askToggle],
    ].map { closing in
        spaced(["spaces", space, "history", space, "blocking", flexibleSpace, location, flexibleSpace] + closing)
    }

    // MARK: - Variables

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String
    /// Where this one starts out.
    @ObservationIgnored let initial: [String]
    /// The items Customize Toolbar offers that this one doesn't start out with.
    var optional: [String] { Self.items.filter { !initial.contains($0) } }
    /// The items in the order the person left them, spaces included.
    private var orderKey: String { key + ".order" }
    private var hiddenKey: String { key + ".hiddenItems" }
    /// Which of Ohm's own arrangements the person's change started from.
    private var versionKey: String { key + ".version" }
    /// The person's items, with every extension that ever had a place, showing or not.
    private(set) var order: [String]

    // MARK: - Initializers

    init(
        defaults: UserDefaults = .standard, key: String = "ohm.toolbar",
        initial: [String] = BrowserToolbarArrangement.initial
    ) {
        (self.defaults, self.key, self.initial, order) = (defaults, key, initial, [])
        order = savedOrder(
            from: defaults.stringArray(forKey: orderKey) ?? initial,
            without: Set(defaults.stringArray(forKey: hiddenKey) ?? []),
            version: defaults.integer(forKey: versionKey))
    }

    // MARK: - Actions - Order

    /// What a toolbar shows whose Space shows the icons `extensions`: one that has no place yet goes in
    /// front of the buttons that end the toolbar.
    func items(showing extensions: [String]) -> [String] {
        let shown = order.filter { !Self.isExtension($0) || extensions.contains($0) }
        return Self.adding(extensions.filter { !order.contains($0) }, to: shown)
    }

    /// Keeps the order the person left a toolbar in. The icons it doesn't show keep their places, since
    /// an extension's record says whether it shows, and another Space's may.
    func keep(_ items: [String]) {
        var kept = items
        for (index, name) in order.enumerated() where Self.isExtension(name) && !kept.contains(name) {
            let before = order[..<index].last { !Self.isSpace($0) && kept.contains($0) }
            kept.insert(name, at: before.flatMap(kept.firstIndex).map { $0 + 1 } ?? 0)
        }
        if kept != order { order = kept }
        defaults.set(kept, forKey: orderKey)
        defaults.set(Self.version, forKey: versionKey)
        defaults.set(Self.items.filter { !kept.contains($0) }.sorted(), forKey: hiddenKey)
    }

    /// `kept` without what the person took out or Ohm no longer has, and with what Ohm has gained since. What
    /// was Ohm's own arrangement becomes the one it has now; the person's stays theirs.
    private func savedOrder(from kept: [String], without hidden: Set<String>, version: Int) -> [String] {
        var seen = Set<String>()
        var order = kept.filter {
            Self.isSpace($0)
                || ((Self.items.contains($0) || Self.isExtension($0)) && !hidden.contains($0)
                    && seen.insert($0).inserted)
        }
        let own = order.filter { !Self.isExtension($0) }
        if version < Self.version, order.contains(Self.askToggle),
            Self.former.contains(where: { $0.filter { !hidden.contains($0) } == own })
        {
            order.removeAll { $0 == Self.askToggle || optional.contains($0) }
            if order.last == Self.space { order.removeLast() }
            order += Self.spaced([Self.space]) + [Self.askToggle]
        }
        return Self.adding(
            initial.filter { !Self.isSpace($0) && !order.contains($0) && !hidden.contains($0) }, to: order)
    }

    /// Before macOS 26 no glass sets groups apart, and a space is a gap between buttons.
    private static func spaced(_ items: [String]) -> [String] {
        if #available(macOS 26, *) { items } else { items.filter { $0 != space } }
    }

    private static func adding(_ added: [String], to order: [String]) -> [String] {
        var order = order
        order.insert(contentsOf: added, at: order.firstIndex(where: closingItems.contains) ?? order.count)
        return order
    }

    // MARK: - Actions - Panes

    /// How wide Ask is before the toolbar divides above it. Until then its edge is still under the pill that
    /// opens it, which stays where it is.
    static func dividingWidth(for items: [String]) -> CGFloat { items.last == askToggle ? 93 : 1 }

    /// `items` as the toolbar shows them. Beside Ask, what belongs to it goes after the `askDivider`, with the pill
    /// that closes it still at the far end where the person has it last. The pill opens Ask in a tab too, so no other
    /// button does there.
    static func dividing(_ items: [String], besideAsk: Bool, showingAskItems: Bool) -> [String] {
        guard besideAsk else { return items }
        let shownItems = showingAskItems ? askItems : []
        guard items.last == askToggle else { return items + [askDivider] + shownItems }
        let page = Array(items.dropLast(1 + spacesBeforeToggle(in: items)))
        return page + [askDivider] + shownItems.filter { $0 != askExpand } + [flexibleSpace, askToggle]
    }

    /// The person's items in a toolbar that shows `shown`, with the spaces `order` has where the toolbar divides.
    static func items(in shown: [String], keeping order: [String]) -> [String] {
        var items = shown
        if let edge = items.firstIndex(of: sidebarDivider) { items.removeSubrange(...edge) }
        if let divide = items.firstIndex(of: askDivider) {
            let closes = items[divide...].contains(askToggle)
            let spaces = order.last == askToggle ? spacesBeforeToggle(in: order) : 0
            items =
                Array(items[..<divide])
                + (closes ? order.dropLast().suffix(spaces) + [askToggle] : [])
        }
        return items.filter { !askItems.contains($0) && $0 != softwareUpdate && $0 != viewScreen }
    }

    /// How many fixed spaces set the pill that opens Ask apart at the end of `items`.
    private static func spacesBeforeToggle(in items: [String]) -> Int {
        items.dropLast().reversed().prefix { $0 == space }.count
    }

    private static func isSpace(_ name: String) -> Bool { name == space || name == flexibleSpace }

    private static func isExtension(_ name: String) -> Bool {
        WebKitExtensionActions.Item.extensionID(of: name) != nil
    }
}
