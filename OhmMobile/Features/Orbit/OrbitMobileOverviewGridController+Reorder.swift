import UIKit

extension OrbitMobileOverviewGridController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    // MARK: - Actions - Moving

    /// Puts the tab at `index` among the open ones.
    private func move(_ tabID: UUID, to index: Int) {
        guard let space = model.browser.shownSpace, let tab = openTabs.first(where: { $0.id == tabID }) else { return }
        let next = openTabs.filter { $0.id != tabID }.dropFirst(index).first?.id
        UISelectionFeedbackGenerator(view: collectionView).selectionChanged()
        _ = model.browser.moveTab(
            tabID, matching: BrowserSpaceRuntimeAssignment(space: space), to: tab.placement, before: next)
    }

    /// What moves the tab by so many places, or nil where there is none.
    func moving(_ tabID: UUID, by step: Int) -> (() -> Void)? {
        guard query.isEmpty, let index = openTabs.firstIndex(where: { $0.id == tabID }),
            openTabs.indices.contains(index + step)
        else { return nil }
        return { [weak self] in self?.move(tabID, to: index + step) }
    }

    // MARK: - Actions - Dragging

    func collectionView(
        _ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession, at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard query.isEmpty, let tab = tab(at: indexPath), let space = model.browser.shownSpace else { return [] }
        let provider = NSItemProvider()
        let dragged = BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        provider.register(dragged)
        let item = UIDragItem(itemProvider: provider)
        item.localObject = tab.id
        return [item]
    }

    // Only a card that leaves its place holds the others: a held one may open its menu instead.
    func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: any UIDragSession) {
        isDragging = true
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: any UIDragSession) {
        isDragging = false
    }

    // MARK: - Actions - Dropping

    func collectionView(
        _ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard collectionView.hasActiveDrag, let path = destinationIndexPath,
            dataSource.sectionIdentifier(for: path.section) == .tabs
        else { return UICollectionViewDropProposal(operation: .cancel) }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
        guard let path = coordinator.destinationIndexPath, let item = coordinator.items.first?.dragItem,
            let tabID = item.localObject as? UUID
        else { return }
        move(tabID, to: path.item)
        isDragging = false
        updatePropertiesIfNeeded()
        coordinator.drop(item, toItemAt: path)
    }

    func collectionView(
        _ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath
    ) -> UIDragPreviewParameters? { lifted(at: indexPath) }

    func collectionView(
        _ collectionView: UICollectionView, dropPreviewParametersForItemAt indexPath: IndexPath
    ) -> UIDragPreviewParameters? { lifted(at: indexPath) }

    /// A card is its face alone while a finger has it, and as it lands.
    private func lifted(at path: IndexPath) -> UIDragPreviewParameters? {
        guard let face = card(at: path)?.face else { return nil }
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = face.outline
        return parameters
    }
}
