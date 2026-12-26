import Foundation
import Observation

/// Per-device order and visibility of the customizable trailing toolbar items
/// on iPad. Extension pinning lives in the core (`InstalledExtension.pinned`),
/// shared with the Mac; this type remembers only item order and which built-in
/// items are hidden.
@Observable
@MainActor
final class OrbitIPadToolbarArrangement {
    // MARK: - Types

    /// A built-in trailing toolbar item that can be shown, hidden or reordered.
    enum BuiltIn: String, CaseIterable, Identifiable {
        case ask
        case newTab
        case spaces
        case share
        case downloads
        case adBlocker
        case reader

        var id: String { rawValue }

        var title: String {
            switch self {
            case .ask: String(localized: "Agents")
            case .newTab: String(localized: "New Tab")
            case .spaces: String(localized: "Spaces")
            case .share: String(localized: "Share")
            case .downloads: String(localized: "Downloads")
            case .adBlocker: String(localized: "Ad Blocker")
            case .reader: String(localized: "Reader")
            }
        }

        var symbol: String {
            switch self {
            case .ask: "sparkles"
            case .newTab: "plus"
            case .spaces: "square.grid.2x2"
            case .share: "square.and.arrow.up"
            case .downloads: "arrow.down.circle"
            case .adBlocker: "shield.lefthalf.filled"
            case .reader: "text.page"
            }
        }
    }

    /// How many trailing items fit beside the principal field or compact tabs.
    struct Layout: Equatable {
        let shown: [String]
        let overflow: [String]
        let historyInOverflow: Bool
        let leadingWidth: CGFloat
        let trailingWidth: CGFloat
        let principalWidth: CGFloat
    }

    // MARK: - Static Variables

    static let shared = OrbitIPadToolbarArrangement()
    static let buttonWidth: CGFloat = 46

    static let extensionPrefix = "extension."
    static let defaultOrder: [String] = [
        BuiltIn.share.rawValue, BuiltIn.ask.rawValue, BuiltIn.newTab.rawValue, BuiltIn.spaces.rawValue,
    ]
    static let defaultHidden: Set<String> = [
        BuiltIn.downloads.rawValue, BuiltIn.adBlocker.rawValue, BuiltIn.reader.rawValue,
    ]
    private static let orderKey = "orbit.ipad.toolbar.order"
    private static let hiddenKey = "orbit.ipad.toolbar.hiddenItems"
    private static let builtInIDs = Set(BuiltIn.allCases.map(\.rawValue))
    /// Trailing buttons that newly installed extensions appear in front of.
    private static let closingIDs = Set([BuiltIn.ask.rawValue, BuiltIn.newTab.rawValue, BuiltIn.spaces.rawValue])

    // MARK: - Variables

    @ObservationIgnored private let defaults: UserDefaults
    /// Saved order of built-in and extension item identifiers.
    private(set) var order: [String]
    /// Built-in item identifiers the person took out of the toolbar.
    private(set) var hiddenItems: Set<String>

    // MARK: - Initializers

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let savedOrder = defaults.stringArray(forKey: Self.orderKey) ?? Self.defaultOrder
        let savedHidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? Array(Self.defaultHidden))
        let hidden = savedHidden.intersection(Self.builtInIDs)
        hiddenItems = hidden
        order = Self.sanitized(order: savedOrder, hidden: hidden)
    }

    // MARK: - Actions - Identifiers

    static func extensionItemID(for extensionID: String) -> String {
        extensionPrefix + extensionID
    }

    static func extensionID(of itemID: String) -> String? {
        itemID.hasPrefix(extensionPrefix) ? String(itemID.dropFirst(extensionPrefix.count)) : nil
    }

    static func builtIn(for itemID: String) -> BuiltIn? {
        BuiltIn(rawValue: itemID)
    }

    // MARK: - Actions - Order

    /// Items currently in the toolbar, in saved order. Pinned extensions not
    /// yet recorded are inserted before the closing built-in buttons.
    func toolbarItems(pinnedExtensionIDs: [String]) -> [String] {
        let pinnedItems = pinnedExtensionIDs.map(Self.extensionItemID(for:))
        let pinnedSet = Set(pinnedItems)
        var shown = order.filter { id in
            if Self.builtInIDs.contains(id) { return !hiddenItems.contains(id) }
            return pinnedSet.contains(id)
        }
        let added = pinnedItems.filter { !shown.contains($0) }
        if !added.isEmpty {
            let index = shown.firstIndex(where: Self.closingIDs.contains) ?? shown.count
            shown.insert(contentsOf: added, at: index)
        }
        return shown
    }

    /// Built-in items currently hidden from the toolbar, in canonical order.
    func moreBuiltInItems() -> [BuiltIn] {
        BuiltIn.allCases.filter { hiddenItems.contains($0.rawValue) }
    }

    /// Replaces the visible arrangement while preserving saved positions of
    /// extensions belonging to other Spaces or currently unpinned.
    func keep(_ items: [String], visibleExtensionIDs: Set<String>) {
        let visibleItems = Set(visibleExtensionIDs.map(Self.extensionItemID(for:)))
        var seen = Set<String>()
        var kept = items.filter { id in
            (Self.builtInIDs.contains(id) || visibleItems.contains(id)) && seen.insert(id).inserted
        }
        for (index, id) in order.enumerated() where Self.extensionID(of: id) != nil && !visibleItems.contains(id) {
            guard !kept.contains(id) else { continue }
            let previous = order[..<index].last { kept.contains($0) }
            kept.insert(id, at: previous.flatMap(kept.firstIndex).map { $0 + 1 } ?? 0)
        }
        order = kept
        hiddenItems = Self.builtInIDs.subtracting(kept)
        persist()
    }

    func add(_ builtIn: BuiltIn) {
        let id = builtIn.rawValue
        hiddenItems.remove(id)
        if !order.contains(id) {
            let index = order.firstIndex(where: { $0 == BuiltIn.spaces.rawValue }) ?? order.count
            order.insert(id, at: index)
        }
        persist()
    }

    func remove(_ builtIn: BuiltIn) {
        let id = builtIn.rawValue
        hiddenItems.insert(id)
        order.removeAll { $0 == id }
        persist()
    }

    func reset() {
        order = Self.defaultOrder
        hiddenItems = Self.defaultHidden
        defaults.removeObject(forKey: Self.orderKey)
        defaults.removeObject(forKey: Self.hiddenKey)
    }

    private func persist() {
        defaults.set(order, forKey: Self.orderKey)
        defaults.set(Array(hiddenItems).sorted(), forKey: Self.hiddenKey)
    }

    private static func sanitized(order rawOrder: [String], hidden: Set<String>) -> [String] {
        var seen = Set<String>()
        var cleaned = rawOrder.filter { id in
            let isBuiltIn = builtInIDs.contains(id) && !hidden.contains(id)
            let isExtension = extensionID(of: id).map { !$0.isEmpty } ?? false
            return (isBuiltIn || isExtension) && seen.insert(id).inserted
        }
        let missing = BuiltIn.allCases.map(\.rawValue).filter { !hidden.contains($0) && !cleaned.contains($0) }
        if !missing.isEmpty {
            let index = cleaned.firstIndex(where: closingIDs.contains) ?? cleaned.count
            cleaned.insert(contentsOf: missing, at: index)
        }
        return cleaned
    }

    // MARK: - Actions - Layout

    /// Fits as many trailing items as possible beside the centered principal
    /// item, moving excess items last-first into the overflow menu.
    static func layout(
        items: [String],
        totalWidth: CGFloat,
        leadingWidth: CGFloat,
        extraTrailingWidth: CGFloat = 0,
        leadingWidthWithoutHistory: CGFloat? = nil,
        itemWidth: CGFloat = buttonWidth,
        overflowWidth: CGFloat = buttonWidth,
        groupPadding: CGFloat = 12,
        preferredPrincipalWidth: CGFloat = OrbitMobileTokens.ipadFieldWidth,
        minPrincipalWidth: CGFloat = 240
    ) -> Layout {
        func width(count: Int, hasOverflow: Bool) -> CGFloat {
            let controls = CGFloat(count) * itemWidth + (hasOverflow ? overflowWidth : 0)
            let glass = controls > 0 ? controls + groupPadding : 0
            return extraTrailingWidth + glass
        }

        guard totalWidth > 0 else {
            return Layout(
                shown: items,
                overflow: [],
                historyInOverflow: false,
                leadingWidth: leadingWidth,
                trailingWidth: width(count: items.count, hasOverflow: false),
                principalWidth: preferredPrincipalWidth)
        }

        // Move history into More only after the other items have yielded and
        // there still isn't room for the page menu, address and reload button.
        let compactLeading = leadingWidthWithoutHistory ?? leadingWidth
        let minimumTrailing = width(count: 0, hasOverflow: !items.isEmpty)
        let historyInOverflow = compactLeading < leadingWidth && totalWidth < leadingWidth + 120 + minimumTrailing
        let leading = min(totalWidth, historyInOverflow ? compactLeading : leadingWidth)
        let remaining = totalWidth - leading
        let targetPrincipal = min(preferredPrincipalWidth, max(minPrincipalWidth, totalWidth - 2 * leading))
        let maxTrailing = min(remaining - minPrincipalWidth, (totalWidth - targetPrincipal) / 2)

        var count = items.count
        var trailing = width(count: count, hasOverflow: historyInOverflow)
        while count > 0 && trailing > maxTrailing {
            count -= 1
            trailing = width(count: count, hasOverflow: true)
        }

        // Keep the field centered when possible. Once only the menu remains,
        // even the preferred minimum must fit between the two groups.
        trailing = min(trailing, remaining)
        let centered = totalWidth - 2 * max(leading, trailing)
        return Layout(
            shown: Array(items.prefix(count)),
            overflow: Array(items.dropFirst(count)),
            historyInOverflow: historyInOverflow,
            leadingWidth: leading,
            trailingWidth: trailing,
            principalWidth: min(remaining - trailing, max(minPrincipalWidth, centered)))
    }
}
