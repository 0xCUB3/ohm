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
    @ObservationIgnored private var rowsStorage: [SidebarRow] = []
    /// How many tabs the core counts in this list and its descendants.
    var tabCount: Int { observed(\.tabCountStorage, as: \.tabCount) }
    @ObservationIgnored private var tabCountStorage = 0

    // MARK: - Actions - Changes

    /// Store both values before announcing either change.
    func update(_ list: SidebarList) {
        let countChanged = tabCountStorage != list.tabCount
        tabCountStorage = list.tabCount
        publish(list.rows, into: \.rowsStorage, as: \.rows)
        if countChanged { withMutation(keyPath: \.tabCount) {} }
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
}

extension SidebarListModel: BrowserStoreFirstObservable {}
