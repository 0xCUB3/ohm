import Foundation

/// What the Passwords list is sorted by. Items that tie stand by title.
struct OrbitPasswordOrder: Identifiable, Hashable, Sendable {
    // MARK: - Static Variables

    static let title = OrbitPasswordOrder(id: "title", title: "Title", symbol: "textformat") {
        $0.title.localizedStandardCompare($1.title)
    }
    static let website = OrbitPasswordOrder(id: "website", title: "Website", symbol: "globe") {
        ($0.sites.first?.host ?? $0.title).localizedStandardCompare($1.sites.first?.host ?? $1.title)
    }
    static let edited = OrbitPasswordOrder(id: "edited", title: "Date Edited", symbol: "pencil") {
        compare($1.changedAt, $0.changedAt)
    }
    static let created = OrbitPasswordOrder(id: "created", title: "Date Created", symbol: "calendar") {
        compare($1.createdAt, $0.createdAt)
    }
    static let offered = [edited, created, website, title]

    // MARK: - Variables

    let id: String
    let title: LocalizedStringResource
    let symbol: String
    private let compare: @Sendable (VaultListItem, VaultListItem) -> ComparisonResult

    // MARK: - Initializers

    private init(
        id: String, title: LocalizedStringResource, symbol: String,
        compare: @escaping @Sendable (VaultListItem, VaultListItem) -> ComparisonResult
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.compare = compare
    }

    static func named(_ id: String) -> OrbitPasswordOrder { offered.first { $0.id == id } ?? title }

    // MARK: - Actions - Sorting

    func sorted(_ items: [VaultListItem]) -> [VaultListItem] {
        items.sorted { left, right in
            let order = compare(left, right)
            return order == .orderedSame ? left.precedes(right) : order == .orderedAscending
        }
    }

    private static func compare(_ left: Date, _ right: Date) -> ComparisonResult { left.compare(right) }

    // MARK: - Actions - Comparing

    static func == (left: OrbitPasswordOrder, right: OrbitPasswordOrder) -> Bool { left.id == right.id }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
