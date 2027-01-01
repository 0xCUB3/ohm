import SwiftUI

/// Keeps a strip's entries and widths while what they follow from stays the same.
@MainActor
final class OrbitTabStripCache {
    // MARK: - Types

    private struct FolderSnapshot {
        let id: UUID
        let rows: [SidebarRow]
    }

    private struct Structure {
        let spaceID: UUID
        let currentRows: [SidebarRow]
        let folders: [FolderSnapshot]
        let missingCardIDs: [UUID]
        let listing: OrbitTabStripModel.Listing
    }

    struct WidthRequest: Equatable {
        let memberCounts: [Int]
        let visibleWidth: CGFloat
        let minimumWidth: CGFloat
        let splitMemberMinimumWidth: CGFloat
        let heldCount: Int?
        let selectedMinimum: CGFloat
        let selectedIndex: Int?
    }

    // MARK: - Variables

    private var structure: Structure?
    private var widths: (request: WidthRequest, widths: [CGFloat])?

    // MARK: - Actions - Entries

    func listing(
        in space: SpaceModel, shownCards: [TabStateModel], isAgentTabSelected: Bool
    ) -> OrbitTabStripModel.Listing {
        let currentRows = space.sidebar.section(.current).rows
        let missingCardIDs =
            isAgentTabSelected
            ? []
            : shownCards.compactMap { $0.placement != .pinned ? $0.id : nil }
        if let cached = structure,
            cached.spaceID == space.id,
            cached.currentRows == currentRows,
            cached.missingCardIDs == missingCardIDs,
            cached.folders.allSatisfy({ space.sidebar.inside($0.id).rows == $0.rows })
        {
            return cached.listing
        }
        var ordered: [OrbitTabStripModel.Entry] = []
        var seen: Set<UUID> = []
        var folders: [FolderSnapshot] = []
        for row in space.leafRows(of: currentRows, onFolder: { folders.append(FolderSnapshot(id: $0, rows: $1)) }) {
            let ids = row.kind == .split ? row.members : [row.id]
            let tabs = ids.compactMap(space.shownTab).filter { seen.insert($0.id).inserted }
            guard let first = tabs.first else { continue }
            ordered.append(OrbitTabStripModel.Entry(id: tabs.count > 1 ? row.id : first.id, tabs: tabs))
        }
        if !isAgentTabSelected {
            let missing = shownCards.filter { $0.placement != .pinned && seen.insert($0.id).inserted }
            if missing.count > 1, let groupID = missing.first?.splitGroupID,
                missing.allSatisfy({ $0.splitGroupID == groupID })
            {
                ordered.insert(OrbitTabStripModel.Entry(id: groupID, tabs: missing), at: 0)
            } else {
                for shown in missing.reversed() {
                    ordered.insert(
                        OrbitTabStripModel.Entry(id: shown.id, tabs: [shown]),
                        at: shown.placement == .saved ? 0 : ordered.endIndex)
                }
            }
        }
        let listing = OrbitTabStripModel.Listing(ordered)
        structure = Structure(
            spaceID: space.id, currentRows: currentRows, folders: folders, missingCardIDs: missingCardIDs,
            listing: listing)
        return listing
    }

    // MARK: - Actions - Widths

    func widths(for request: WidthRequest) -> [CGFloat] {
        if let widths, widths.request == request { return widths.widths }
        let resolved = OrbitTabStripLayout.itemWidths(
            entryMemberCounts: request.memberCounts, availableWidth: request.visibleWidth,
            minimumWidth: request.minimumWidth, splitMemberMinimumWidth: request.splitMemberMinimumWidth,
            heldCount: request.heldCount, selectedMinimum: request.selectedMinimum,
            selectedIndex: request.selectedIndex)
        widths = (request, resolved)
        return resolved
    }
}
