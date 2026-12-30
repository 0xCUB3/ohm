import Foundation
import Observation

/// One list a Space's sidebar shows together, the top level of a section or
/// the inside of a folder, observed on its own: a move redraws only the list
/// it moves within, and a new title or address redraws no list. Its rows are
/// stored before they are announced; see `BrowserStoreFirstObservable`.
@MainActor
@Observable
final class SidebarListModel {
    // MARK: - Variables

    /// The rows in order. A collapsed folder's list still holds its rows.
    var rows: [SidebarRow] { observed(\.rowsStorage, as: \.rows) }
    @ObservationIgnored private var rowsStorage: [SidebarRow]
    /// How many tabs the core counts in this list and its descendants.
    var tabCount: Int { observed(\.tabCountStorage, as: \.tabCount) }
    @ObservationIgnored private var tabCountStorage = 0
    /// Whether there is at least one tab, observed apart from the exact count.
    var hasTabs: Bool {
        access(keyPath: \.hasTabs)
        return tabCountStorage > 0
    }
    /// Whether the list holds no row, observed apart from the rows, so a view
    /// that asks only this hears nothing of a move.
    var isEmpty: Bool { observed(\.isEmptyStorage, as: \.isEmpty) }
    @ObservationIgnored private var isEmptyStorage: Bool
    /// Whether the list holds a tab or a split row and not only folders,
    /// observed apart from the rows.
    var holdsTabRows: Bool { observed(\.holdsTabRowsStorage, as: \.holdsTabRows) }
    @ObservationIgnored private var holdsTabRowsStorage: Bool

    // MARK: - Initializers

    init(rows: [SidebarRow] = []) {
        rowsStorage = rows
        isEmptyStorage = rows.isEmpty
        holdsTabRowsStorage = Self.holdsTabRows(rows)
    }

    // MARK: - Actions - Changes

    /// Takes the list's rows again, announcing them only when they differ,
    /// and whether the list is empty or holds tab rows only when that
    /// changes. Every value is stored before any is announced.
    func update(_ list: SidebarList) {
        let countChanged = tabCountStorage != list.tabCount
        let hadTabs = tabCountStorage > 0
        tabCountStorage = list.tabCount
        updateRows(list.rows)
        if countChanged { withMutation(keyPath: \.tabCount) {} }
        if hadTabs != (tabCountStorage > 0) { withMutation(keyPath: \.hasTabs) {} }
    }

    private func updateRows(_ rows: [SidebarRow]) {
        guard rowsStorage != rows else { return }
        let isEmpty = rows.isEmpty
        let holdsTabRows = Self.holdsTabRows(rows)
        let emptinessChanged = isEmptyStorage != isEmpty
        let tabRowsChanged = holdsTabRowsStorage != holdsTabRows
        rowsStorage = rows
        isEmptyStorage = isEmpty
        holdsTabRowsStorage = holdsTabRows
        withMutation(keyPath: \.rows) {}
        if emptinessChanged { withMutation(keyPath: \.isEmpty) {} }
        if tabRowsChanged { withMutation(keyPath: \.holdsTabRows) {} }
    }

    // MARK: - Actions - Placement

    /// Where the tab `moving` goes to sit just after the row that is or holds
    /// `id`: before the next row's first tab, or before the next folder, or at
    /// the end of the list when no row but its own follows.
    func placement(after id: UUID, moving: UUID) -> (beforeTab: UUID?, beforeFolder: UUID?) {
        guard let index = rows.firstIndex(where: { $0.id == id || $0.members.contains(id) }),
            let next = rows[(index + 1)...].first(where: { $0.id != moving && !$0.members.contains(moving) })
        else { return (nil, nil) }
        return next.kind.opensList ? (nil, next.id) : (next.members.first ?? next.id, nil)
    }

    private static func holdsTabRows(_ rows: [SidebarRow]) -> Bool {
        rows.contains { !$0.kind.opensList }
    }
}

extension SidebarListModel: BrowserStoreFirstObservable {}
