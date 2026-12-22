import AppKit
import Observation

/// How the person arranged the toolbar, which every browser window shows. Each window's toolbar has an
/// identifier of its own and follows this, since AppKit would add to every toolbar sharing one what is
/// added to any of them, Ask's buttons included, and raises where a toolbar already has the item.
@Observable
@MainActor
final class BrowserToolbarArrangement {
    // MARK: - Static Variables

    static let shared = BrowserToolbarArrangement()

    private static let hiddenKey = "ohm.toolbar.hiddenItems"
    /// The items in the order the person left them, spaces included.
    private static let orderKey = "ohm.toolbar.order"
    static let location = "location"
    static let askToggle = "ask"
    /// Ask's own items, which only show above it and are no part of the person's order.
    static let askItems = ["ask.history", "ask.new", "ask.more"]
    private static let divider = NSToolbarItem.Identifier.inspectorTrackingSeparator.rawValue
    private static let space = NSToolbarItem.Identifier.space.rawValue
    private static let flexibleSpace = NSToolbarItem.Identifier.flexibleSpace.rawValue
    /// The items an extension's icon goes in front of.
    private static let closingItems = ["downloads", "share", "activity", "askTab", askToggle, "newTab"]
    private static let leadingItems = ["sidebar", "spaces", "history", "blocking"]
    private static let items = leadingItems + [location] + closingItems

    /// Where everything starts out. Each group sits in its own glass, as Safari's do.
    static var initial: [String] {
        guard #available(macOS 26, *) else { return items }
        return ["sidebar", "spaces", space, "history", space, "blocking", flexibleSpace, location, flexibleSpace]
            + closingItems
    }

    // MARK: - Variables

    @ObservationIgnored private let defaults: UserDefaults
    /// The person's items, with every extension that ever had a place, showing or not.
    private(set) var order: [String]

    // MARK: - Initializers

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        order = Self.order(
            from: defaults.stringArray(forKey: Self.orderKey) ?? Self.initial,
            without: Set(defaults.stringArray(forKey: Self.hiddenKey) ?? []))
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
        defaults.set(kept, forKey: Self.orderKey)
        defaults.set(Self.items.filter { !kept.contains($0) }.sorted(), forKey: Self.hiddenKey)
    }

    /// `kept` without what the person took out or Ohm no longer has, and with what Ohm has gained since.
    private static func order(from kept: [String], without hidden: Set<String>) -> [String] {
        var seen = Set<String>()
        let order = kept.filter {
            isSpace($0) || ((items.contains($0) || isExtension($0)) && !hidden.contains($0) && seen.insert($0).inserted)
        }
        return adding(items.filter { !order.contains($0) && !hidden.contains($0) }, to: order)
    }

    private static func adding(_ added: [String], to order: [String]) -> [String] {
        var order = order
        order.insert(contentsOf: added, at: order.firstIndex(where: closingItems.contains) ?? order.count)
        return order
    }

    // MARK: - Actions - Ask

    /// `items` with Ask open: what sits above it goes after the divider, and the button that closes it at
    /// the far end. Ask's own items join once there is `room` for them.
    static func dividing(_ items: [String], room: Bool) -> [String] {
        items.filter { $0 != askToggle } + [divider] + (room ? askItems : [])
            + (items.contains(askToggle) ? [flexibleSpace, askToggle] : [])
    }

    /// The person's items in a toolbar that shows `shown`. The button past the divider goes back to the place
    /// `order` has for it, wherever what the person moved around it left that place.
    static func items(in shown: [String], keeping order: [String]) -> [String] {
        guard let divide = shown.firstIndex(of: divider) else { return shown.filter { !askItems.contains($0) } }
        var items = shown[..<divide].filter { !askItems.contains($0) }
        guard shown[divide...].contains(askToggle) else { return items }
        let before = order.filter { $0 != askToggle }
        var place = order.firstIndex(of: askToggle) ?? before.count
        let changes = items.difference(from: before)
        place -= changes.removals.count { $0.offset < place }
        for change in changes.insertions where change.offset < place { place += 1 }
        items.insert(askToggle, at: min(place, items.count))
        return items
    }

    private static func isSpace(_ name: String) -> Bool { name == space || name == flexibleSpace }

    private static func isExtension(_ name: String) -> Bool {
        WebKitExtensionActions.Item.extensionID(of: name) != nil
    }
}

extension CollectionDifference.Change {
    fileprivate var offset: Int {
        switch self {
        case .insert(let offset, _, _), .remove(let offset, _, _): offset
        }
    }
}
