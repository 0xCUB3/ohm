import SwiftUI
import UIKit

/// UIKit-powered tab overview grid matching Safari on iOS and iPadOS 27.
///
/// Owns a `UICollectionView` with compositional layout, diffable data source,
/// prefetching for 60+ tabs, smooth swipe-left-to-close with live reflow,
/// native lift-and-gap drag reordering, context menus, and exact cell frame
/// queries for the page-to-card zoom transition.
@MainActor
final class OrbitMobileTabOverviewController: UIViewController {
    // MARK: - Types

    enum Section: Hashable, Sendable {
        case favorites
        case tabs
        case saved
        case device(UUID)
    }

    enum Item: Hashable, Sendable {
        case favorite(UUID)
        case tab(UUID)
        case savedEntry(id: UUID, tabID: UUID?, depth: Int, isFolder: Bool)
        case deviceTab(deviceID: UUID, tabID: UUID)
    }

    struct Context {
        let model: MobileBrowserRootModel
        let sync: BrowserSync?
        let isPad: Bool
        let isCompactHeight: Bool
        let query: String
        let onSelectTab: (UUID) -> Void
        let onCloseOverview: () -> Void
        let onShareURL: (URL, String) -> Void
        let onStepSpace: (Int) -> Void
    }

    // MARK: - Static Variables

    private static let cardCornerRadius = OrbitMobileTokens.cardCornerRadius
    private static let closeHitInset: CGFloat = -12
    private static let favoriteReuseID = "FavoriteCell"
    private static let tabReuseID = "TabCell"
    private static let rowReuseID = "RowCell"
    private static let headerReuseID = "SectionHeader"

    // MARK: - Variables

    private(set) lazy var collectionView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.topEdgeEffect.style = .soft
        view.bottomEdgeEffect.style = .soft
        view.dragInteractionEnabled = true
        view.reorderingCadence = .immediate
        view.delegate = self
        view.dragDelegate = self
        view.dropDelegate = self
        view.prefetchDataSource = self
        view.register(OrbitMobileOverviewTabCell.self, forCellWithReuseIdentifier: Self.tabReuseID)
        view.register(OrbitMobileOverviewFavoriteCell.self, forCellWithReuseIdentifier: Self.favoriteReuseID)
        view.register(OrbitMobileOverviewRowCell.self, forCellWithReuseIdentifier: Self.rowReuseID)
        view.register(
            OrbitMobileOverviewHeaderView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: Self.headerReuseID)
        return view
    }()

    private lazy var dataSource = makeDataSource()
    private let emptyContainer = UIView()
    private var emptyContentView: UIContentUnavailableView?
    private let selectionFeedback = UISelectionFeedbackGenerator()
    private let impactFeedback = UIImpactFeedbackGenerator(style: .light)

    private var context: Context?
    private var tabsByID: [UUID: TabStateModel] = [:]
    private var orderedOpenTabIDs: [UUID] = []
    private var foldersByID: [UUID: FolderStateModel] = [:]
    private var deviceTabsByID: [UUID: DeviceTabs] = [:]
    private var hiddenTabID: UUID?
    private var pendingCloseIDs: Set<UUID> = []
    private var lastAppliedSpaceID: UUID?
    private var lastAppliedQuery = ""
    private var lastIsLocked = false
    private var lastIsPrivate = false
    private var isDragging = false
    private var currentInsets = UIEdgeInsets.zero
    private var lastLayoutSize = CGSize.zero

    private lazy var backgroundTapRecognizer: UITapGestureRecognizer = {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleBackgroundTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        return tap
    }()

    private lazy var spaceSwipeRecognizer: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSpaceSwipe))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        return pan
    }()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.isHidden = true
        view.addSubview(emptyContainer)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyContainer.topAnchor.constraint(equalTo: view.topAnchor),
            emptyContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        collectionView.addGestureRecognizer(backgroundTapRecognizer)
        collectionView.addGestureRecognizer(spaceSwipeRecognizer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (controller: OrbitMobileTabOverviewController, _) in
            controller.collectionView.collectionViewLayout.invalidateLayout()
            controller.refreshVisibleCellsAppearance()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size
        if size != lastLayoutSize, size.width > 0 {
            lastLayoutSize = size
            collectionView.collectionViewLayout.invalidateLayout()
        }
    }

    // MARK: - Actions - Updates

    func apply(context: Context, animated: Bool) {
        let previousSpaceID = lastAppliedSpaceID
        let previousQuery = lastAppliedQuery
        let previousLocked = lastIsLocked
        let previousPrivate = lastIsPrivate

        self.context = context
        context.model.tabPictures.onPictureReady = { [weak self] tabID, image in
            self?.updatePicture(image, for: tabID)
        }

        let model = context.model
        let browser = model.browser
        let isLocked = model.selectedSpaceIsLocked
        let isPrivate = browser.isPrivateBrowsing
        let space = browser.shownSpace
        let trimmedQuery = context.query.trimmingCharacters(in: .whitespacesAndNewlines)

        let spaceChanged = previousSpaceID != space?.id || previousPrivate != isPrivate
        lastAppliedSpaceID = space?.id
        lastAppliedQuery = trimmedQuery
        lastIsLocked = isLocked
        lastIsPrivate = isPrivate

        tabsByID.removeAll(keepingCapacity: true)
        foldersByID.removeAll(keepingCapacity: true)
        deviceTabsByID.removeAll(keepingCapacity: true)
        orderedOpenTabIDs.removeAll(keepingCapacity: true)

        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()

        if let space, isLocked {
            updateEmptyState(.locked(id: space.id, name: space.settings.name, space: space))
            dataSource.apply(snapshot, animatingDifferences: false)
            return
        }

        if let space, !trimmedQuery.isEmpty {
            let matches = model.tabs(matching: trimmedQuery)
            for tab in matches {
                tabsByID[tab.id] = tab
                orderedOpenTabIDs.append(tab.id)
            }
            if !matches.isEmpty {
                snapshot.appendSections([.tabs])
                snapshot.appendItems(matches.map { .tab($0.id) }, toSection: .tabs)
                updateEmptyState(nil)
            } else {
                updateEmptyState(.noSearchResults(trimmedQuery))
            }
        } else if let space {
            let pins = space.shownPins.filter(OrbitMobileTokens.isVisibleMobileTab)
            let openTabs = OrbitUnboxedTabListView.openTabs(in: space).filter { !pendingCloseIDs.contains($0.id) }
            let savedEntries = Self.flattenedEntries(
                space.sidebar.section(.saved).rows, in: space, depth: 0)

            for tab in pins { tabsByID[tab.id] = tab }
            for tab in openTabs {
                tabsByID[tab.id] = tab
                orderedOpenTabIDs.append(tab.id)
            }
            for entry in savedEntries {
                if let folder = entry.folder {
                    foldersByID[folder.id] = folder
                }
                if let tab = entry.tab {
                    tabsByID[tab.id] = tab
                }
            }

            if !pins.isEmpty {
                snapshot.appendSections([.favorites])
                snapshot.appendItems(pins.map { .favorite($0.id) }, toSection: .favorites)
            }
            if !openTabs.isEmpty {
                snapshot.appendSections([.tabs])
                snapshot.appendItems(openTabs.map { .tab($0.id) }, toSection: .tabs)
            }
            if !savedEntries.isEmpty {
                snapshot.appendSections([.saved])
                let items = savedEntries.map {
                    Item.savedEntry(id: $0.rowID, tabID: $0.tab?.id, depth: $0.depth, isFolder: $0.folder != nil)
                }
                snapshot.appendItems(items, toSection: .saved)
            }
            if let sync = context.sync, !isPrivate {
                for device in sync.devices(in: space.id) where !device.tabs.isEmpty {
                    let section = Section.device(device.device.id)
                    deviceTabsByID[device.device.id] = device
                    snapshot.appendSections([section])
                    snapshot.appendItems(
                        device.tabs.map { .deviceTab(deviceID: device.device.id, tabID: $0.id) },
                        toSection: section)
                }
            }

            if snapshot.numberOfItems == 0 {
                updateEmptyState(isPrivate ? .privateEmpty : .noOpenTabs)
            } else {
                updateEmptyState(nil)
            }
        } else {
            updateEmptyState(isPrivate ? .privateEmpty : .noOpenTabs)
        }

        // Wait until an active drag finishes before replacing snapshot ordering.
        guard !isDragging else { return }

        let shouldAnimate =
            animated && !UIAccessibility.isReduceMotionEnabled && !spaceChanged && previousQuery == trimmedQuery
            && previousLocked == isLocked

        let currentSnapshot = dataSource.snapshot()
        let itemsToReconfigure = snapshot.itemIdentifiers.filter { item in
            guard currentSnapshot.indexOfItem(item) != nil else { return false }
            switch item {
            case .tab, .favorite: return true
            case .savedEntry, .deviceTab: return true
            }
        }

        if spaceChanged && !UIAccessibility.isReduceMotionEnabled {
            dataSource.apply(snapshot, animatingDifferences: false)
        } else {
            dataSource.apply(snapshot, animatingDifferences: shouldAnimate)
        }

        if !itemsToReconfigure.isEmpty {
            var updated = dataSource.snapshot()
            let existing = itemsToReconfigure.filter { updated.indexOfItem($0) != nil }
            if !existing.isEmpty {
                updated.reconfigureItems(existing)
                dataSource.apply(updated, animatingDifferences: false)
            }
        }

        if spaceChanged && !isLocked {
            let shownID = browser.shownTab?.id
            scrollToTab(shownID, animated: false)
            prefetchSurrounding(shownID)
        }
    }

    func setContentInsets(top: CGFloat, bottom: CGFloat) {
        let insets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        guard insets != currentInsets else { return }
        currentInsets = insets
        collectionView.contentInset = insets
        collectionView.verticalScrollIndicatorInsets = insets
    }

    /// Animates a directional Space switch transition inside the overview grid.
    func animateSpaceSlide(forward: Bool) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let width = max(1, collectionView.bounds.width)
        let offset = forward ? width * 0.28 : -width * 0.28
        collectionView.transform = CGAffineTransform(translationX: offset, y: 0)
        collectionView.alpha = 0.25
        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 0.9,
            initialSpringVelocity: 0.4,
            options: [.allowUserInteraction, .curveEaseOut]
        ) {
            self.collectionView.transform = .identity
            self.collectionView.alpha = 1
        }
    }

    // MARK: - Actions - Transition Geometry

    /// Synchronously ensures `tabID`'s card is laid out and visible so the zoom
    /// transition lands directly on its exact frame without a jump.
    func prepareForTransition(to tabID: UUID?) {
        guard let tabID else { return }
        collectionView.layoutIfNeeded()
        scrollToTab(tabID, animated: false)
        collectionView.layoutIfNeeded()
        prefetchSurrounding(tabID)
    }

    /// Returns a clean snapshot of the card face (without its close button) for
    /// zoom transitions when no cached page image exists yet.
    func snapshotCardFace(for tabID: UUID) -> UIView? {
        guard let path = dataSource.indexPath(for: .tab(tabID)),
            let cell = collectionView.cellForItem(at: path) as? OrbitMobileOverviewTabCell
        else { return nil }
        return cell.snapshotFaceWithoutClose()
    }

    /// Returns the card face's frame in window coordinates (excluding the label).
    func cardFrameInWindow(for tabID: UUID) -> CGRect? {
        guard let window = view.window else { return nil }
        let item = Item.tab(tabID)
        guard let indexPath = dataSource.indexPath(for: item) else { return nil }
        collectionView.layoutIfNeeded()
        if let cell = collectionView.cellForItem(at: indexPath) as? OrbitMobileOverviewTabCell {
            return cell.faceView.convert(cell.faceView.bounds, to: window)
        }
        guard let attributes = collectionView.layoutAttributesForItem(at: indexPath) else { return nil }
        let cellFrame = attributes.frame
        let labelSpace = OrbitMobileOverviewTabCell.estimatedLabelAreaHeight(for: traitCollection)
        let faceRect = CGRect(
            x: cellFrame.minX,
            y: cellFrame.minY,
            width: cellFrame.width,
            height: max(40, cellFrame.height - labelSpace))
        return collectionView.convert(faceRect, to: window)
    }

    /// Hides the target cell's face while the flying snapshot occupies its slot.
    func setTransitionHiddenTab(_ tabID: UUID?) {
        let previous = hiddenTabID
        hiddenTabID = tabID
        if let previous, let path = dataSource.indexPath(for: .tab(previous)),
            let cell = collectionView.cellForItem(at: path) as? OrbitMobileOverviewTabCell
        {
            cell.setFaceHidden(false)
        }
        if let tabID, let path = dataSource.indexPath(for: .tab(tabID)),
            let cell = collectionView.cellForItem(at: path) as? OrbitMobileOverviewTabCell
        {
            cell.setFaceHidden(true)
        }
    }

    /// Immediately updates a visible card's snapshot image without reloading cells.
    func updatePicture(_ image: UIImage, for tabID: UUID) {
        guard let path = dataSource.indexPath(for: .tab(tabID)),
            let cell = collectionView.cellForItem(at: path) as? OrbitMobileOverviewTabCell
        else { return }
        cell.setPicture(image)
    }

    // MARK: - Actions - Scrolling & Prefetch

    private func scrollToTab(_ tabID: UUID?, animated: Bool) {
        guard let tabID, let indexPath = dataSource.indexPath(for: .tab(tabID)) else { return }
        let isVisible = collectionView.indexPathsForVisibleItems.contains(indexPath)
        guard !isVisible else { return }
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: animated)
    }

    private func prefetchSurrounding(_ tabID: UUID?) {
        guard let context, !context.model.selectedSpaceIsLocked else { return }
        let centerIndex = tabID.flatMap { orderedOpenTabIDs.firstIndex(of: $0) } ?? 0
        let low = max(0, centerIndex - 8)
        let high = min(orderedOpenTabIDs.count, centerIndex + 12)
        guard low < high else { return }
        context.model.tabPictures.prefetch(Array(orderedOpenTabIDs[low..<high]))
    }

    // MARK: - Actions - Empty State

    private enum EmptyState: Equatable {
        case locked(id: UUID, name: String, space: SpaceModel)
        case noSearchResults(String)
        case privateEmpty
        case noOpenTabs

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.locked(let aID, let aName, _), .locked(let bID, let bName, _)): aID == bID && aName == bName
            case (.noSearchResults(let a), .noSearchResults(let b)): a == b
            case (.privateEmpty, .privateEmpty), (.noOpenTabs, .noOpenTabs): true
            default: false
            }
        }
    }

    private var shownEmptyState: EmptyState?

    private func updateEmptyState(_ state: EmptyState?) {
        guard state != shownEmptyState else { return }
        shownEmptyState = state
        emptyContentView?.removeFromSuperview()
        emptyContentView = nil

        guard let state else {
            emptyContainer.isHidden = true
            collectionView.isHidden = false
            return
        }

        var config: UIContentUnavailableConfiguration
        switch state {
        case .locked(_, let name, let space):
            config = .empty()
            config.image = UIImage(systemName: "lock.fill")
            config.text = name
            var button = UIButton.Configuration.filled()
            button.title = String(localized: "Unlock")
            button.cornerStyle = .capsule
            config.button = button
            config.buttonProperties.primaryAction = UIAction { [weak self] _ in
                guard let model = self?.context?.model else { return }
                Task { await model.unlockSelectedSpace() }
            }
            collectionView.isHidden = true
        case .noSearchResults(let query):
            config = .search()
            config.secondaryText = String(localized: "No tabs matching “\(query)”.")
            collectionView.isHidden = false
        case .privateEmpty:
            config = .empty()
            config.image = UIImage(systemName: "hand.raised.fill")
            config.text = String(localized: "Private Browsing")
            config.secondaryText = String(
                localized: "Private tabs stay separate from your Spaces and are cleared when closed.")
            collectionView.isHidden = false
        case .noOpenTabs:
            config = .empty()
            config.image = UIImage(systemName: "square.on.square")
            config.text = String(localized: "No Open Tabs")
            collectionView.isHidden = false
        }

        let contentView = UIContentUnavailableView(configuration: config)
        contentView.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.topAnchor.constraint(equalTo: emptyContainer.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: emptyContainer.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: emptyContainer.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: emptyContainer.bottomAnchor),
        ])
        emptyContentView = contentView
        emptyContainer.isHidden = false
    }

    // MARK: - Actions - Gestures

    @objc private func handleBackgroundTap(_ recognizer: UITapGestureRecognizer) {
        guard let context else { return }
        let location = recognizer.location(in: collectionView)
        if collectionView.indexPathForItem(at: location) == nil {
            context.onCloseOverview()
        }
    }

    @objc private func handleSpaceSwipe(_ recognizer: UIPanGestureRecognizer) {
        guard let context, lastAppliedQuery.isEmpty, recognizer.state == .ended else { return }
        let translation = recognizer.translation(in: collectionView)
        let velocity = recognizer.velocity(in: collectionView)
        let projected = translation.x + velocity.x * 0.16
        guard abs(projected) > 72 else { return }
        context.onStepSpace(projected < 0 ? 1 : -1)
    }

    // MARK: - Actions - Layout

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] sectionIndex, environment in
            guard let self, let section = self.dataSource.sectionIdentifier(for: sectionIndex) else { return nil }
            let width = environment.container.effectiveContentSize.width
            let isCompactHeight = self.context?.isCompactHeight ?? false
            let isPad = self.context?.isPad ?? (UIDevice.current.userInterfaceIdiom == .pad)

            switch section {
            case .favorites:
                let item = NSCollectionLayoutItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(0.25), heightDimension: .absolute(48)))
                item.contentInsets = .init(top: 0, leading: 3, bottom: 0, trailing: 3)
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(48)),
                    subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 6
                let sideInset: CGFloat = isPad ? 20 : 13
                sec.contentInsets = .init(top: 6, leading: sideInset, bottom: 10, trailing: sideInset)
                return sec

            case .tabs:
                let columns: Int
                let aspect: CGFloat
                let sideInset: CGFloat
                let colSpacing: CGFloat
                let rowSpacing: CGFloat

                if isCompactHeight {
                    columns = width > 720 ? 3 : 2
                    aspect = OrbitMobileTokens.cardLandscapeAspect
                    sideInset = 16
                    colSpacing = 16
                    rowSpacing = 18
                } else if isPad {
                    columns = width >= 1000 ? 3 : 2
                    aspect = 0.77
                    sideInset = 20
                    colSpacing = 20
                    rowSpacing = 24
                } else {
                    columns = width >= 540 ? 3 : 2
                    aspect = OrbitMobileTokens.cardUprightAspect
                    sideInset = 16
                    colSpacing = 16
                    rowSpacing = 20
                }

                let totalSpacing = sideInset * 2 + colSpacing * CGFloat(columns - 1)
                let cardWidth = floor((max(120, width) - totalSpacing) / CGFloat(columns))
                let faceHeight = round(cardWidth / aspect)
                let labelHeight = OrbitMobileOverviewTabCell.estimatedLabelAreaHeight(
                    for: environment.traitCollection)
                let itemHeight = faceHeight + labelHeight

                let itemSize = NSCollectionLayoutSize(
                    widthDimension: .absolute(cardWidth), heightDimension: .absolute(itemHeight))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let groupSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1), heightDimension: .absolute(itemHeight))
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: groupSize, repeatingSubitem: item, count: columns)
                group.interItemSpacing = .fixed(colSpacing)
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = rowSpacing
                sec.contentInsets = .init(top: 10, leading: sideInset, bottom: 20, trailing: sideInset)
                return sec

            case .saved, .device:
                let item = NSCollectionLayoutItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(46)))
                let group = NSCollectionLayoutGroup.vertical(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(46)),
                    subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.interGroupSpacing = 2
                let sideInset: CGFloat = isPad ? 20 : 14
                sec.contentInsets = .init(top: 4, leading: sideInset, bottom: 16, trailing: sideInset)
                let headerSize = NSCollectionLayoutSize(
                    widthDimension: .fractionalWidth(1), heightDimension: .estimated(36))
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize,
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top)
                sec.boundarySupplementaryItems = [header]
                return sec
            }
        }
    }

    // MARK: - Actions - Data Source

    private func makeDataSource() -> UICollectionViewDiffableDataSource<Section, Item> {
        let ds = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            [weak self] collectionView, indexPath, item in
            guard let self, let context = self.context else { return nil }
            let model = context.model
            let favicons = model.browser.core.state.favicons

            switch item {
            case .tab(let tabID):
                guard
                    let cell = collectionView.dequeueReusableCell(
                        withReuseIdentifier: Self.tabReuseID, for: indexPath) as? OrbitMobileOverviewTabCell
                else { return nil }
                guard let tab = self.tabsByID[tabID] else { return cell }
                let title = OrbitMobileTokens.title(for: tab, chat: model.shownChat)
                let isSelected = tabID == model.browser.shownTab?.id
                let canClose = !tab.placement.isDurable
                let picture = model.tabPictures.loadPicture(for: tabID)
                let icon = favicons.image(of: tabID).flatMap(UIImage.init(data:))
                let canMoveEarlier = (self.orderedOpenTabIDs.firstIndex(of: tabID) ?? 0) > 0
                let canMoveLater =
                    (self.orderedOpenTabIDs.firstIndex(of: tabID) ?? .max) < self.orderedOpenTabIDs.count - 1

                cell.configure(
                    tab: tab,
                    title: title,
                    picture: picture,
                    favicon: icon,
                    isSelected: isSelected,
                    canClose: canClose,
                    isFaceHidden: tabID == self.hiddenTabID,
                    onClose: { [weak self, weak cell] in
                        guard let self else { return }
                        self.closeTab(tabID, from: cell, swipeOut: false)
                    },
                    onSwipeClose: { [weak self, weak cell] in
                        guard let self else { return }
                        self.closeTab(tabID, from: cell, swipeOut: true)
                    },
                    onMoveEarlier: canMoveEarlier
                        ? { [weak self] in self?.moveTabRelative(tabID, delta: -1) } : nil,
                    onMoveLater: canMoveLater
                        ? { [weak self] in self?.moveTabRelative(tabID, delta: 1) } : nil
                )
                return cell

            case .favorite(let tabID):
                guard
                    let cell = collectionView.dequeueReusableCell(
                        withReuseIdentifier: Self.favoriteReuseID, for: indexPath) as? OrbitMobileOverviewFavoriteCell
                else { return nil }
                guard let tab = self.tabsByID[tabID] else { return cell }
                let icon = favicons.image(of: tabID).flatMap(UIImage.init(data:))
                let title = OrbitMobileTokens.title(for: tab, chat: model.shownChat)
                cell.configure(
                    title: title, favicon: icon, isSelected: tabID == model.browser.shownTab?.id)
                return cell

            case .savedEntry(let id, let tabID, let depth, let isFolder):
                guard
                    let cell = collectionView.dequeueReusableCell(
                        withReuseIdentifier: Self.rowReuseID, for: indexPath) as? OrbitMobileOverviewRowCell
                else { return nil }
                if isFolder, let folder = self.foldersByID[id] {
                    let title = folder.title.isEmpty ? String(localized: "Folder") : folder.title
                    let symbol = folder.isCollapsed ? "folder" : "folder.fill"
                    cell.configure(
                        title: title, icon: UIImage(systemName: symbol), depth: depth, isSelected: false,
                        disclosureCollapsed: folder.isCollapsed)
                } else if let tabID, let tab = self.tabsByID[tabID] {
                    let icon = favicons.image(of: tabID).flatMap(UIImage.init(data:))
                    let title = OrbitMobileTokens.title(for: tab, chat: model.shownChat)
                    cell.configure(
                        title: title, icon: icon, depth: depth,
                        isSelected: tabID == model.browser.shownTab?.id, disclosureCollapsed: nil)
                }
                return cell

            case .deviceTab(let deviceID, let tabID):
                guard
                    let cell = collectionView.dequeueReusableCell(
                        withReuseIdentifier: Self.rowReuseID, for: indexPath) as? OrbitMobileOverviewRowCell
                else { return nil }
                if let tab = self.deviceTabsByID[deviceID]?.tabs.first(where: { $0.id == tabID }) {
                    let title = tab.title.isEmpty ? tab.url : tab.title
                    cell.configure(
                        title: title, icon: UIImage(systemName: "laptopcomputer.and.iphone"), depth: 0,
                        isSelected: false, disclosureCollapsed: nil)
                }
                return cell
            }
        }

        ds.supplementaryViewProvider = {
            [weak self] (collectionView: UICollectionView, kind: String, indexPath: IndexPath) in
            guard let self, kind == UICollectionView.elementKindSectionHeader,
                let header = collectionView.dequeueReusableSupplementaryView(
                    ofKind: kind, withReuseIdentifier: Self.headerReuseID, for: indexPath)
                    as? OrbitMobileOverviewHeaderView,
                let section = self.dataSource.sectionIdentifier(for: indexPath.section)
            else { return nil }
            switch section {
            case .saved:
                header.configure(title: String(localized: "Saved"))
            case .device(let deviceID):
                let name = self.deviceTabsByID[deviceID]?.device.name ?? ""
                header.configure(
                    title: name.isEmpty
                        ? String(localized: "From Another Device")
                        : String(localized: "From \(name)"))
            case .favorites, .tabs:
                header.configure(title: "")
            }
            return header
        }
        return ds
    }

    private func refreshVisibleCellsAppearance() {
        for cell in collectionView.visibleCells {
            if let tabCell = cell as? OrbitMobileOverviewTabCell {
                tabCell.refreshAppearance()
            }
        }
    }

    // MARK: - Actions - Closing & Reordering

    private func closeTab(_ tabID: UUID, from cell: OrbitMobileOverviewTabCell?, swipeOut: Bool) {
        guard let context, !pendingCloseIDs.contains(tabID) else { return }
        pendingCloseIDs.insert(tabID)
        impactFeedback.impactOccurred()

        // Immediately remove the tab from the diffable snapshot so neighboring cards
        // glide smoothly into place *while* a swiped card is still leaving the screen.
        var snapshot = dataSource.snapshot()
        let item = Item.tab(tabID)
        if snapshot.indexOfItem(item) != nil {
            if swipeOut, let cell {
                // Let the sliding card fly off above neighbors while they reflow.
                let overlay = cell.snapshotView(afterScreenUpdates: false)
                cell.isHidden = true
                if let overlay {
                    overlay.frame = cell.convert(cell.bounds, to: view)
                    view.addSubview(overlay)
                    UIView.animate(
                        withDuration: 0.24,
                        delay: 0,
                        options: [.curveEaseOut, .allowUserInteraction]
                    ) {
                        overlay.transform = CGAffineTransform(translationX: -self.view.bounds.width, y: 0)
                        overlay.alpha = 0
                    } completion: { _ in
                        overlay.removeFromSuperview()
                    }
                }
            }
            snapshot.deleteItems([item])
            dataSource.apply(snapshot, animatingDifferences: !UIAccessibility.isReduceMotionEnabled)
        }

        context.model.tabPictures.forget(tab: tabID)
        context.model.closeTab(tabID)
        pendingCloseIDs.remove(tabID)
    }

    private func moveTabRelative(_ tabID: UUID, delta: Int) {
        guard let context, let space = context.model.browser.shownSpace,
            let from = orderedOpenTabIDs.firstIndex(of: tabID)
        else { return }
        let to = from + delta
        guard orderedOpenTabIDs.indices.contains(to), let tab = tabsByID[tabID] else { return }
        let nextID = from < to ? orderedOpenTabIDs.dropFirst(to + 1).first : orderedOpenTabIDs[to]
        selectionFeedback.selectionChanged()
        _ = context.model.browser.moveTab(
            tabID, matching: BrowserSpaceRuntimeAssignment(space: space), to: tab.placement, before: nextID)
    }

    // MARK: - Actions - Context Menu

    private func tabContextMenu(for tab: TabStateModel) -> UIMenu? {
        guard let context, let space = context.model.browser.shownSpace else { return nil }
        let model = context.model
        let browser = model.browser
        let isShown = tab.id == browser.shownTab?.id
        let page = isShown ? model.pages.activePage : nil
        let savedURL = tab.url.flatMap(URL.init(string:))

        var groups: [UIMenu] = []

        if let page, page.readerModeState.canToggle {
            let readerAction = UIAction(
                title: String(localized: page.readerModeState.actionTitle),
                image: UIImage(systemName: "text.page")
            ) { _ in page.toggleReaderMode() }
            groups.append(UIMenu(options: .displayInline, children: [readerAction]))
        }

        var shareActions: [UIAction] = []
        if tab.surface == .webPage, let url = page?.live.displayURL ?? savedURL {
            let copied = browser.core.linkToCopy(url, title: page?.live.title ?? tab.displayTitle)
            if let cleanURL = copied.url {
                shareActions.append(
                    UIAction(title: String(localized: "Share"), image: UIImage(systemName: "square.and.arrow.up")) {
                        [weak self] _ in
                        self?.context?.onShareURL(cleanURL, page?.live.title ?? tab.displayTitle)
                    })
                shareActions.append(
                    UIAction(title: String(localized: "Copy Link"), image: UIImage(systemName: "doc.on.doc")) { _ in
                        BrowserPageLinkClipboard.copy(copied)
                    })
            }
        }
        shareActions.append(
            UIAction(
                title: tab.placement == .pinned
                    ? String(localized: "Unpin Favorite") : String(localized: "Pin to Favorites"),
                image: UIImage(systemName: tab.placement == .pinned ? "star.slash" : "star")
            ) { _ in
                _ = try? browser.togglePin(tab.id)
            })
        groups.append(UIMenu(options: .displayInline, children: shareActions))

        if tab.surface == .webPage {
            var pageActions: [UIAction] = []
            if let url = page?.live.documentURL ?? savedURL,
                let blocking = SiteContentBlockingSwitch(core: browser.core, spaceID: space.id, url: url)
            {
                pageActions.append(
                    UIAction(title: blocking.menuTitle, image: UIImage(systemName: blocking.menuSystemImage)) { _ in
                        Task { await model.toggleAdBlocker(blocking, for: tab.id) }
                    })
            }
            if !browser.isPrivateBrowsing, page?.live.displayURL ?? savedURL != nil {
                pageActions.append(
                    UIAction(title: String(localized: "Ask about Page"), image: UIImage(systemName: "sparkles")) { _ in
                        model.selectTab(tab.id)
                        model.send(.ask(attachingPage: true))
                    })
            }
            if !pageActions.isEmpty {
                groups.append(UIMenu(options: .displayInline, children: pageActions))
            }
        }

        var tabActions: [UIAction] = []
        if tab.surface == .webPage {
            tabActions.append(
                UIAction(
                    title: String(localized: "Duplicate Tab"), image: UIImage(systemName: "plus.square.on.square")
                ) { _ in
                    _ = browser.duplicateTab(tab.id, in: space.id)
                    model.pages.select()
                })
            if !isShown {
                tabActions.append(
                    UIAction(title: String(localized: "Reload"), image: UIImage(systemName: "arrow.clockwise")) { _ in
                        model.reloadTab(tab.id)
                    })
            }
        }
        if context.isPad,
            browser.canSplitTabWithSelectedTab(tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
        {
            tabActions.append(
                UIAction(
                    title: String(localized: "Split with Current Tab"),
                    image: UIImage(systemName: "rectangle.split.2x1")
                ) { _ in
                    model.splitWithShownTab(tab.id)
                    context.onCloseOverview()
                })
        }
        if !tab.placement.isDurable {
            tabActions.append(
                UIAction(
                    title: String(localized: "Close Tab"), image: UIImage(systemName: "xmark"),
                    attributes: .destructive
                ) { [weak self] _ in
                    guard let self else { return }
                    let cell = self.dataSource.indexPath(for: .tab(tab.id)).flatMap {
                        self.collectionView.cellForItem(at: $0) as? OrbitMobileOverviewTabCell
                    }
                    self.closeTab(tab.id, from: cell, swipeOut: false)
                })
        }
        groups.append(UIMenu(options: .displayInline, children: tabActions))
        return UIMenu(children: groups)
    }

    // MARK: - Helpers

    private struct FlattenedEntry {
        let rowID: UUID
        let depth: Int
        let folder: FolderStateModel?
        let tab: TabStateModel?
    }

    private static func flattenedEntries(_ rows: [SidebarRow], in space: SpaceModel, depth: Int) -> [FlattenedEntry] {
        var result: [FlattenedEntry] = []
        for row in rows {
            if row.kind.opensList, let folder = space.folders.model(row.id) {
                result.append(FlattenedEntry(rowID: row.id, depth: depth, folder: folder, tab: nil))
                if !folder.isCollapsed {
                    result.append(
                        contentsOf: flattenedEntries(space.sidebar.inside(folder.id).rows, in: space, depth: depth + 1))
                }
            } else {
                let ids = row.members.isEmpty ? [row.id] : row.members
                for id in ids {
                    guard let tab = space.shownTab(id),
                        OrbitMobileTokens.isVisibleMobileTab(tab),
                        tab.placement != .pinned
                    else { continue }
                    result.append(FlattenedEntry(rowID: tab.id, depth: depth, folder: nil, tab: tab))
                }
            }
        }
        return result
    }
}

// MARK: - UICollectionViewDelegate

extension OrbitMobileTabOverviewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let context, let item = dataSource.itemIdentifier(for: indexPath) else { return }
        switch item {
        case .tab(let tabID), .favorite(let tabID):
            context.onSelectTab(tabID)
        case .savedEntry(let id, let tabID, _, let isFolder):
            if isFolder, let space = context.model.browser.shownSpace, let folder = foldersByID[id] {
                context.model.browser.setFolderCollapsed(folder.id, in: space.id, isCollapsed: !folder.isCollapsed)
            } else if let tabID {
                context.onSelectTab(tabID)
            }
        case .deviceTab(let deviceID, let tabID):
            guard let tab = deviceTabsByID[deviceID]?.tabs.first(where: { $0.id == tabID }),
                !tab.url.isEmpty
            else { return }
            context.model.open(tab.url, inNewTab: true)
            context.onCloseOverview()
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first, let item = dataSource.itemIdentifier(for: indexPath),
            let context
        else { return nil }

        switch item {
        case .tab(let tabID):
            guard let tab = tabsByID[tabID] else { return nil }
            return UIContextMenuConfiguration(identifier: tabID as NSUUID, previewProvider: nil) { [weak self] _ in
                self?.tabContextMenu(for: tab)
            }
        case .favorite(let tabID):
            guard let tab = tabsByID[tabID] else { return nil }
            return UIContextMenuConfiguration(identifier: tabID as NSUUID, previewProvider: nil) { _ in
                UIMenu(children: [
                    UIAction(title: String(localized: "Unpin Favorite"), image: UIImage(systemName: "pin.slash")) { _ in
                        _ = try? context.model.browser.togglePin(tabID)
                    }
                ])
            }
        case .savedEntry(_, let tabID, _, let isFolder) where !isFolder:
            guard let tabID, let tab = tabsByID[tabID] else { return nil }
            return UIContextMenuConfiguration(identifier: tabID as NSUUID, previewProvider: nil) { [weak self] _ in
                self?.tabContextMenu(for: tab)
            }
        default:
            return nil
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? OrbitMobileOverviewTabCell else { return nil }
        let params = UIPreviewParameters()
        params.backgroundColor = .clear
        params.visiblePath = UIBezierPath(
            roundedRect: cell.faceView.bounds, cornerRadius: Self.cardCornerRadius)
        return UITargetedPreview(view: cell.faceView, parameters: params)
    }
}

// MARK: - UICollectionViewDataSourcePrefetching

extension OrbitMobileTabOverviewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard let context, !context.model.selectedSpaceIsLocked else { return }
        let ids = indexPaths.compactMap { indexPath -> UUID? in
            if case .tab(let tabID) = dataSource.itemIdentifier(for: indexPath) { return tabID }
            return nil
        }
        if !ids.isEmpty { context.model.tabPictures.prefetch(ids) }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        guard let context else { return }
        let ids = indexPaths.compactMap { indexPath -> UUID? in
            if case .tab(let tabID) = dataSource.itemIdentifier(for: indexPath) { return tabID }
            return nil
        }
        if !ids.isEmpty { context.model.tabPictures.cancelPrefetch(ids) }
    }
}

// MARK: - Drag & Drop Reordering

extension OrbitMobileTabOverviewController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: any UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard lastAppliedQuery.isEmpty, !lastIsLocked,
            case .tab(let tabID) = dataSource.itemIdentifier(for: indexPath),
            let context, let space = context.model.browser.shownSpace
        else { return [] }
        let provider = NSItemProvider()
        provider.register(BrowserTabDragItem(tabID: tabID, spaceID: space.id, profileID: space.profileID))
        let item = UIDragItem(itemProvider: provider)
        item.localObject = tabID
        item.previewProvider = { [weak collectionView] () -> UIDragPreview? in
            guard let cell = collectionView?.cellForItem(at: indexPath) as? OrbitMobileOverviewTabCell else {
                return nil
            }
            let params = UIDragPreviewParameters()
            params.backgroundColor = .clear
            params.visiblePath = UIBezierPath(
                roundedRect: cell.faceView.bounds, cornerRadius: Self.cardCornerRadius)
            return UIDragPreview(view: cell.faceView, parameters: params)
        }
        isDragging = true
        return [item]
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dragPreviewParametersForItemAt indexPath: IndexPath
    ) -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? OrbitMobileOverviewTabCell else { return nil }
        let params = UIDragPreviewParameters()
        params.backgroundColor = .clear
        params.visiblePath = UIBezierPath(roundedRect: cell.faceView.bounds, cornerRadius: Self.cardCornerRadius)
        return params
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: any UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard collectionView.hasActiveDrag, lastAppliedQuery.isEmpty,
            let destinationIndexPath,
            case .tabs = dataSource.sectionIdentifier(for: destinationIndexPath.section)
        else {
            return UICollectionViewDropProposal(operation: .cancel)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
        defer { isDragging = false }
        guard let destinationIndexPath = coordinator.destinationIndexPath,
            let item = coordinator.items.first,
            let sourceIndexPath = item.sourceIndexPath,
            let tabID = item.dragItem.localObject as? UUID,
            case .tab(let destTabID) = dataSource.itemIdentifier(for: destinationIndexPath),
            let context, let space = context.model.browser.shownSpace,
            let movedTab = tabsByID[tabID]
        else { return }

        var snapshot = dataSource.snapshot()
        if snapshot.indexOfItem(.tab(tabID)) != nil, snapshot.indexOfItem(.tab(destTabID)) != nil {
            if sourceIndexPath.item < destinationIndexPath.item {
                snapshot.moveItem(.tab(tabID), afterItem: .tab(destTabID))
            } else {
                snapshot.moveItem(.tab(tabID), beforeItem: .tab(destTabID))
            }
            dataSource.apply(snapshot, animatingDifferences: true)
        }
        coordinator.drop(item.dragItem, toItemAt: destinationIndexPath)

        let nextID: UUID? = {
            if sourceIndexPath.item < destinationIndexPath.item {
                guard let idx = orderedOpenTabIDs.firstIndex(of: destTabID) else { return nil }
                return orderedOpenTabIDs.dropFirst(idx + 1).first { $0 != tabID }
            }
            return destTabID
        }()
        selectionFeedback.selectionChanged()
        _ = context.model.browser.moveTab(
            tabID, matching: BrowserSpaceRuntimeAssignment(space: space), to: movedTab.placement, before: nextID)
    }

    func collectionView(
        _ collectionView: UICollectionView, dragSessionDidEnd session: any UIDragSession
    ) {
        isDragging = false
        if let context {
            apply(context: context, animated: true)
        }
    }
}

// MARK: - UIGestureRecognizerDelegate

extension OrbitMobileTabOverviewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === backgroundTapRecognizer {
            let point = touch.location(in: collectionView)
            return collectionView.indexPathForItem(at: point) == nil
        }
        if gestureRecognizer === spaceSwipeRecognizer {
            let point = touch.location(in: collectionView)
            return collectionView.indexPathForItem(at: point) == nil
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === spaceSwipeRecognizer {
            let velocity = spaceSwipeRecognizer.velocity(in: collectionView)
            return abs(velocity.x) > abs(velocity.y) * 1.4
        }
        return true
    }
}

// MARK: - Cells

/// A single tab card in the overview grid matching Safari iOS/iPadOS 27.
final class OrbitMobileOverviewTabCell: UICollectionViewCell {
    // MARK: - Static Variables

    private static let cardCornerRadius = OrbitMobileTokens.cardCornerRadius
    private static let closeButtonSize: CGFloat = 24
    private static let closeButtonInset: CGFloat = 6
    private static let labelTopSpacing: CGFloat = 7
    private static let faviconSize: CGFloat = 15

    static func estimatedLabelAreaHeight(for traits: UITraitCollection) -> CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
        let lines: CGFloat = traits.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
        return ceil(labelTopSpacing + font.lineHeight * lines + 4)
    }

    // MARK: - Variables

    let faceView = UIView()
    private let clipView = UIView()
    private let snapshotImageView = UIImageView()
    private let placeholderIconView = UIImageView()
    private let closeButton = OrbitPaddedHitButton(type: .system)
    private let titleRow = UIStackView()
    private let faviconView = UIImageView()
    private let titleLabel = UILabel()
    private let swipePan = UIPanGestureRecognizer()

    private var onClose: (() -> Void)?
    private var onSwipeClose: (() -> Void)?
    private var onMoveEarlier: (() -> Void)?
    private var onMoveLater: (() -> Void)?
    private var isTabSelected = false
    private var canCloseTab = true
    private var currentPictureSize = CGSize.zero

    // MARK: - Initializers

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Setup

    private func setupViews() {
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        clipsToBounds = false
        contentView.clipsToBounds = false

        faceView.layer.cornerRadius = Self.cardCornerRadius
        faceView.layer.cornerCurve = .continuous
        faceView.layer.shadowColor = UIColor.black.cgColor
        faceView.layer.shadowOffset = CGSize(width: 0, height: 4)
        faceView.layer.shadowRadius = 10
        faceView.backgroundColor = .secondarySystemGroupedBackground
        contentView.addSubview(faceView)

        clipView.layer.cornerRadius = Self.cardCornerRadius
        clipView.layer.cornerCurve = .continuous
        clipView.clipsToBounds = true
        clipView.backgroundColor = .secondarySystemGroupedBackground
        faceView.addSubview(clipView)

        snapshotImageView.contentMode = .scaleToFill
        snapshotImageView.clipsToBounds = true
        clipView.addSubview(snapshotImageView)

        placeholderIconView.contentMode = .scaleAspectFit
        placeholderIconView.tintColor = .tertiaryLabel
        placeholderIconView.layer.cornerRadius = 10
        placeholderIconView.layer.cornerCurve = .continuous
        placeholderIconView.clipsToBounds = true
        clipView.addSubview(placeholderIconView)

        var closeConfig = UIButton.Configuration.plain()
        closeConfig.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5, weight: .bold))
        closeConfig.baseForegroundColor = UIColor.label.withAlphaComponent(0.75)
        closeConfig.background.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.86)
        closeConfig.background.cornerRadius = Self.closeButtonSize / 2
        closeConfig.contentInsets = .zero
        closeButton.configuration = closeConfig
        closeButton.hitInset = UIEdgeInsets(top: -10, left: -10, bottom: -10, right: -10)
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        closeButton.accessibilityElementsHidden = true
        faceView.addSubview(closeButton)

        faviconView.contentMode = .scaleAspectFill
        faviconView.layer.cornerRadius = 3.5
        faviconView.layer.cornerCurve = .continuous
        faviconView.clipsToBounds = true
        faviconView.tintColor = .secondaryLabel
        faviconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            faviconView.widthAnchor.constraint(equalToConstant: Self.faviconSize),
            faviconView.heightAnchor.constraint(equalToConstant: Self.faviconSize),
        ])

        titleLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13, weight: .semibold))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 5
        titleRow.addArrangedSubview(faviconView)
        titleRow.addArrangedSubview(titleLabel)
        contentView.addSubview(titleRow)

        swipePan.addTarget(self, action: #selector(handleSwipe(_:)))
        swipePan.maximumNumberOfTouches = 1
        swipePan.delegate = self
        contentView.addGestureRecognizer(swipePan)

        isAccessibilityElement = true
        refreshAppearance()
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let labelArea = Self.estimatedLabelAreaHeight(for: traitCollection)
        let faceHeight = max(40, contentView.bounds.height - labelArea)
        let faceFrame = CGRect(x: 0, y: 0, width: contentView.bounds.width, height: faceHeight)
        faceView.frame = faceFrame
        clipView.frame = faceView.bounds
        faceView.layer.shadowPath =
            UIBezierPath(
                roundedRect: faceView.bounds, cornerRadius: Self.cardCornerRadius
            ).cgPath

        layoutSnapshotTopAnchored()
        let iconSize: CGFloat = 44
        placeholderIconView.frame = CGRect(
            x: (clipView.bounds.width - iconSize) / 2,
            y: (clipView.bounds.height - iconSize) / 2,
            width: iconSize, height: iconSize)

        closeButton.frame = CGRect(
            x: faceView.bounds.width - Self.closeButtonSize - Self.closeButtonInset,
            y: Self.closeButtonInset,
            width: Self.closeButtonSize,
            height: Self.closeButtonSize)

        titleLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 1
        let maxRowWidth = max(40, contentView.bounds.width - 8)
        let fitting = titleRow.systemLayoutSizeFitting(
            CGSize(width: maxRowWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .fittingSizeLevel,
            verticalFittingPriority: .fittingSizeLevel)
        let rowWidth = min(maxRowWidth, fitting.width)
        let rowHeight = min(labelArea - Self.labelTopSpacing, max(18, fitting.height))
        titleRow.frame = CGRect(
            x: (contentView.bounds.width - rowWidth) / 2,
            y: faceFrame.maxY + Self.labelTopSpacing,
            width: rowWidth,
            height: rowHeight)
    }

    /// Always aligns page snapshots to the top edge (aspect-fill) so headers stay crisp
    /// and cards never stretch or crop off the top of the page.
    private func layoutSnapshotTopAnchored() {
        let bounds = clipView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard currentPictureSize.width > 0, currentPictureSize.height > 0 else {
            snapshotImageView.frame = bounds
            return
        }
        let imgAspect = currentPictureSize.width / currentPictureSize.height
        let viewAspect = bounds.width / bounds.height
        if imgAspect < viewAspect {
            // Snapshot is taller than card (normal portrait page in 0.71 card): fill width, anchor top.
            let targetHeight = bounds.width / imgAspect
            snapshotImageView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: targetHeight)
        } else {
            // Snapshot is wider than card: fill height, center horizontally.
            let targetWidth = bounds.height * imgAspect
            snapshotImageView.frame = CGRect(
                x: (bounds.width - targetWidth) / 2, y: 0, width: targetWidth, height: bounds.height)
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isHidden = false
        contentView.transform = .identity
        contentView.alpha = 1
        faceView.isHidden = false
        titleRow.isHidden = false
        snapshotImageView.image = nil
        currentPictureSize = .zero
        onClose = nil
        onSwipeClose = nil
        onMoveEarlier = nil
        onMoveLater = nil
    }

    // MARK: - Configuration

    func configure(
        tab: TabStateModel,
        title: String,
        picture: UIImage?,
        favicon: UIImage?,
        isSelected: Bool,
        canClose: Bool,
        isFaceHidden: Bool,
        onClose: @escaping () -> Void,
        onSwipeClose: @escaping () -> Void,
        onMoveEarlier: (() -> Void)?,
        onMoveLater: (() -> Void)?
    ) {
        self.onClose = onClose
        self.onSwipeClose = onSwipeClose
        self.onMoveEarlier = onMoveEarlier
        self.onMoveLater = onMoveLater
        isTabSelected = isSelected
        canCloseTab = canClose

        titleLabel.text = title
        closeButton.isHidden = !canClose
        swipePan.isEnabled = canClose
        setFaceHidden(isFaceHidden)

        if let favicon {
            faviconView.image = favicon
            faviconView.contentMode = .scaleAspectFill
        } else if tab.nativeView == .ask {
            faviconView.image = UIImage(systemName: "sparkles")
            faviconView.contentMode = .scaleAspectFit
        } else if OrbitMobileTokens.isStartSurface(tab) {
            faviconView.image = UIImage(systemName: "safari")
            faviconView.contentMode = .scaleAspectFit
        } else {
            faviconView.image = UIImage(systemName: "globe")
            faviconView.contentMode = .scaleAspectFit
        }

        if let picture {
            setPicture(picture)
        } else {
            snapshotImageView.image = nil
            snapshotImageView.isHidden = true
            currentPictureSize = .zero
            placeholderIconView.isHidden = false
            if let favicon {
                placeholderIconView.image = favicon
                placeholderIconView.contentMode = .scaleAspectFill
            } else {
                let symbolConfig = UIImage.SymbolConfiguration(pointSize: 38, weight: .ultraLight)
                let symbolName =
                    tab.nativeView == .ask
                    ? "sparkles" : (OrbitMobileTokens.isStartSurface(tab) ? "safari" : "globe")
                placeholderIconView.image = UIImage(systemName: symbolName, withConfiguration: symbolConfig)
                placeholderIconView.contentMode = .scaleAspectFit
            }
        }

        accessibilityLabel = title
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        var actions: [UIAccessibilityCustomAction] = []
        if canClose {
            actions.append(
                UIAccessibilityCustomAction(name: String(localized: "Close \(title)")) { [weak self] _ in
                    self?.onClose?()
                    return true
                })
        }
        if let onMoveEarlier {
            actions.append(
                UIAccessibilityCustomAction(name: String(localized: "Move Earlier")) { _ in
                    onMoveEarlier()
                    return true
                })
        }
        if let onMoveLater {
            actions.append(
                UIAccessibilityCustomAction(name: String(localized: "Move Later")) { _ in
                    onMoveLater()
                    return true
                })
        }
        accessibilityCustomActions = actions

        refreshAppearance()
        setNeedsLayout()
    }

    func setPicture(_ image: UIImage) {
        snapshotImageView.image = image
        snapshotImageView.isHidden = false
        placeholderIconView.isHidden = true
        currentPictureSize = image.size
        layoutSnapshotTopAnchored()
    }

    func setFaceHidden(_ hidden: Bool) {
        faceView.isHidden = hidden
        titleRow.isHidden = false
    }

    func snapshotFaceWithoutClose() -> UIView? {
        let wasHidden = closeButton.isHidden
        closeButton.isHidden = true
        let snap = clipView.snapshotView(afterScreenUpdates: true)
        closeButton.isHidden = wasHidden
        return snap
    }

    func refreshAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        faceView.layer.shadowOpacity = isDark ? 0.40 : 0.14
        if isTabSelected {
            clipView.layer.borderWidth = isDark ? 1.0 : 0.5
            clipView.layer.borderColor =
                (isDark ? UIColor.white.withAlphaComponent(0.28) : UIColor.black.withAlphaComponent(0.12)).cgColor
        } else {
            clipView.layer.borderWidth = isDark ? 0.5 : 0
            clipView.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        }
    }

    // MARK: - Actions - Swipe Left to Close

    @objc private func handleSwipe(_ pan: UIPanGestureRecognizer) {
        guard canCloseTab else { return }
        let translation = pan.translation(in: contentView).x
        let width = max(1, contentView.bounds.width)

        switch pan.state {
        case .began, .changed:
            let offset = translation < 0 ? translation : OrbitMobilePageDrag.band(translation, limit: 42)
            contentView.transform = CGAffineTransform(translationX: offset, y: 0)
            let fade = translation < 0 ? min(0.5, max(0, (-translation / width - 0.35) * 0.9)) : 0
            contentView.alpha = 1 - fade

        case .ended:
            let predicted = translation + pan.velocity(in: contentView).x * 0.18
            if translation < 0 && predicted < -width * 0.45 {
                onSwipeClose?()
            } else {
                UIView.animate(
                    withDuration: 0.28,
                    delay: 0,
                    usingSpringWithDamping: 0.88,
                    initialSpringVelocity: 0.3,
                    options: [.allowUserInteraction]
                ) {
                    self.contentView.transform = .identity
                    self.contentView.alpha = 1
                }
            }

        case .cancelled, .failed:
            UIView.animate(withDuration: 0.22) {
                self.contentView.transform = .identity
                self.contentView.alpha = 1
            }

        default:
            break
        }
    }
}

extension OrbitMobileOverviewTabCell: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === swipePan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        guard canCloseTab else { return false }
        let velocity = swipePan.velocity(in: contentView)
        return abs(velocity.x) > abs(velocity.y) * 1.25
    }
}

/// Pinned favorite tile cell shown above open tab cards.
final class OrbitMobileOverviewFavoriteCell: UICollectionViewCell {
    private let tile = UIView()
    private let iconView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        tile.layer.cornerRadius = OrbitMobileTokens.ipadFavoriteTileRadius
        tile.layer.cornerCurve = .continuous
        tile.clipsToBounds = true
        contentView.addSubview(tile)

        iconView.contentMode = .scaleAspectFit
        iconView.layer.cornerRadius = 4
        iconView.layer.cornerCurve = .continuous
        iconView.clipsToBounds = true
        iconView.tintColor = .secondaryLabel
        tile.addSubview(iconView)
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        tile.frame = contentView.bounds
        let size: CGFloat = 22
        iconView.frame = CGRect(
            x: (tile.bounds.width - size) / 2,
            y: (tile.bounds.height - size) / 2,
            width: size, height: size)
    }

    func configure(title: String, favicon: UIImage?, isSelected: Bool) {
        tile.backgroundColor = isSelected ? .secondarySystemFill : .tertiarySystemFill
        tile.layer.borderWidth = isSelected ? 0.5 : 0
        tile.layer.borderColor = UIColor.separator.cgColor
        iconView.image = favicon ?? UIImage(systemName: "globe")
        iconView.contentMode = favicon == nil ? .scaleAspectFit : .scaleAspectFill
        accessibilityLabel = title
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
    }
}

/// Saved tab, folder, or synced device tab row below the open tab cards.
final class OrbitMobileOverviewRowCell: UICollectionViewCell {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let chevronView = UIImageView(image: UIImage(systemName: "chevron.right"))
    private let pill = UIView()
    private var leadingConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        pill.layer.cornerRadius = 10
        pill.layer.cornerCurve = .continuous
        pill.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(pill)

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .secondaryLabel
        iconView.layer.cornerRadius = 4
        iconView.layer.cornerCurve = .continuous
        iconView.clipsToBounds = true
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .medium))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        chevronView.tintColor = .tertiaryLabel
        chevronView.contentMode = .scaleAspectFit
        chevronView.translatesAutoresizingMaskIntoConstraints = false

        pill.addSubview(iconView)
        pill.addSubview(titleLabel)
        pill.addSubview(chevronView)

        let leading = iconView.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 12)
        leadingConstraint = leading
        NSLayoutConstraint.activate([
            pill.topAnchor.constraint(equalTo: contentView.topAnchor),
            pill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            pill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            pill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            pill.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            leading,
            iconView.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: chevronView.leadingAnchor, constant: -8),
            chevronView.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -12),
            chevronView.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            chevronView.widthAnchor.constraint(equalToConstant: 12),
            chevronView.heightAnchor.constraint(equalToConstant: 12),
        ])
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        title: String, icon: UIImage?, depth: Int, isSelected: Bool, disclosureCollapsed: Bool?
    ) {
        titleLabel.text = title
        iconView.image = icon ?? UIImage(systemName: "globe")
        iconView.contentMode = (icon?.isSymbolImage == true || icon == nil) ? .scaleAspectFit : .scaleAspectFill
        leadingConstraint?.constant = 12 + CGFloat(depth) * 14
        pill.backgroundColor = isSelected ? .secondarySystemFill : .clear
        if let disclosureCollapsed {
            chevronView.isHidden = false
            chevronView.transform =
                disclosureCollapsed ? .identity : CGAffineTransform(rotationAngle: .pi / 2)
        } else {
            chevronView.isHidden = true
        }
        accessibilityLabel = title
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
    }
}

/// Section header for Saved and synced device sections.
final class OrbitMobileOverviewHeaderView: UICollectionReusableView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = UIFontMetrics(forTextStyle: .title3).scaledFont(
            for: .systemFont(ofSize: 20, weight: .bold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.accessibilityTraits = .header
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String) {
        label.text = title
        isHidden = title.isEmpty
    }
}

/// UIButton with expanded invisible tap area so small card close marks stay easy to hit.
final class OrbitPaddedHitButton: UIButton {
    var hitInset = UIEdgeInsets.zero

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: hitInset).contains(point)
    }
}
