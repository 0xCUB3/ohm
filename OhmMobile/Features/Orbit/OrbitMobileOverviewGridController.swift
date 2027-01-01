import SwiftUI
import UIKit

/// What shows the grid, and flies a page into its card and out of it.
@MainActor
protocol OrbitMobileOverviewHost: AnyObject {
    var showsCards: Bool { get }
    /// Whether the cards are on their way out.
    var isLeaving: Bool { get }
    var isAtRest: Bool { get }
    /// The tab whose page is in flight, so its card is not.
    var hiddenTabID: UUID? { get }

    func close(to tabID: UUID?)
    /// The cards have their places, once for each grid.
    func cardsDidLayOut()
}

/// A Space's tabs in the tab overview, updated only when the overview is open and idle.
final class OrbitMobileOverviewGridController: UIViewController {
    // MARK: - Types

    enum Section: Hashable {
        case favorites
        case tabs
        case saved
        case device(UUID)
    }

    enum Item: Hashable {
        case favorites
        case tab(UUID)
        case saved(UUID)
        case deviceTab(UUID)
    }

    private struct Listing: Equatable {
        let place: MobileTabsPlace
        let isLocked: Bool
        let query: String
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    let host: any OrbitMobileOverviewHost
    var sync: BrowserSync?
    var query = "" { didSet { if query != oldValue { setNeedsUpdateProperties() } } }
    var insets = EdgeInsets() { didSet { if insets != oldValue { inset() } } }
    var isDragging = false { didSet { if !isDragging { setNeedsUpdateProperties() } } }
    private(set) lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private(set) lazy var dataSource = makeDataSource()
    private(set) var openTabs: [TabStateModel] = [] {
        didSet {
            var byID: [UUID: TabStateModel] = [:]
            byID.reserveCapacity(openTabs.count)
            for tab in openTabs where byID[tab.id] == nil { byID[tab.id] = tab }
            openTabsByID = byID
        }
    }
    private var openTabsByID: [UUID: TabStateModel] = [:]
    private var savedEntries: [UUID: OrbitMobileTabListRow.Entry] = [:]
    private var devices: [UUID: DeviceTabs] = [:]
    private var listing: Listing?
    private var lastVisibilityLeaving: Bool?
    private var lastVisibilityLocked: Bool?
    private var hasLaidOut = false
    private lazy var backgroundTap = UITapGestureRecognizer(target: self, action: #selector(closeOverview))
    private lazy var spaceSwipe = UIPanGestureRecognizer(target: self, action: #selector(stepSpace))

    // MARK: - Initializers

    init(model: MobileBrowserRootModel, host: (any OrbitMobileOverviewHost)? = nil) {
        self.model = model
        self.host = host ?? model.overview
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .interactive
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.reorderingCadence = .immediate
        collectionView.dragInteractionEnabled = true
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.prefetchDataSource = self
        backgroundTap.cancelsTouchesInView = false
        spaceSwipe.maximumNumberOfTouches = 1
        for recognizer in [backgroundTap, spaceSwipe] {
            recognizer.delegate = self
            collectionView.addGestureRecognizer(recognizer)
        }
        applyVisibility()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !hasLaidOut, collectionView.bounds.width > 0, collectionView.numberOfSections > 0 else { return }
        hasLaidOut = true
        model.browser.shownTab.map { scroll(to: $0.id) }
        Task { [host] in host.cardsDidLayOut() }
    }

    private func inset() {
        let covered = UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        collectionView.contentInset = covered
        collectionView.verticalScrollIndicatorInsets = covered
    }

    // MARK: - Actions - Tabs

    /// Keeps the tabs in the window only while the overview shows them. A
    /// hidden view stays in the accessibility tree that automation reads, so
    /// a closed overview's tabs, or a locked Space's, leave the window.
    func applyVisibility() {
        guard isViewLoaded else { return }
        let isLocked = model.selectedSpaceIsLocked
        let hidesAX = host.isLeaving
        let expectedAttached = !isLocked && host.showsCards
        if lastVisibilityLeaving == hidesAX, lastVisibilityLocked == isLocked,
            (collectionView.superview != nil) == expectedAttached
        {
            return
        }
        lastVisibilityLeaving = hidesAX
        lastVisibilityLocked = isLocked
        if isLocked {
            clearSnapshot()
            collectionView.removeFromSuperview()
            return
        }
        guard host.showsCards else {
            // Removing the collection view keeps a closed overview out of the
            // window and accessibility tree while retaining its snapshot for instant reopen.
            collectionView.removeFromSuperview()
            return
        }
        if collectionView.superview == nil {
            // Placed by bounds and centre, as the overview's motion may have it scaled.
            collectionView.bounds.size = view.bounds.size
            collectionView.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            view.addSubview(collectionView)
        }
        view.isUserInteractionEnabled = !hidesAX
        view.accessibilityElementsHidden = hidesAX
        for cell in collectionView.visibleCells {
            if let card = cell as? OrbitMobileOverviewCell {
                card.setPrivacyHidden(hidesAX)
            } else {
                cell.accessibilityElementsHidden = hidesAX
                if hidesAX { cell.accessibilityLabel = nil }
            }
        }
    }

    func clearSnapshot() {
        listing = nil
        openTabs = []
        savedEntries = [:]
        devices = [:]
        if dataSource.snapshot().numberOfItems > 0 || dataSource.snapshot().numberOfSections > 0 {
            dataSource.apply(NSDiffableDataSourceSnapshot<Section, Item>(), animatingDifferences: false)
        }
    }

    override func updateProperties() {
        super.updateProperties()
        applyVisibility()
        guard host.showsCards, !model.selectedSpaceIsLocked else { return }
        guard !isDragging else { return }
        let next = Listing(
            place: model.place, isLocked: model.selectedSpaceIsLocked,
            query: query.trimmingCharacters(in: .whitespacesAndNewlines))
        let previous = listing
        listing = next
        let (entries, elsewhere) = (savedEntries, devices)
        var snapshot = makeSnapshot(of: next)
        let shown = dataSource.snapshot()
        let nextItems = snapshot.itemIdentifiers
        let devicesChanged = elsewhere != devices
        let changed = nextItems.filter { item in
            guard shown.indexOfItem(item) != nil else { return false }
            switch item {
            case .saved(let id): return entries[id] != nil && entries[id] != savedEntries[id]
            case .deviceTab: return devicesChanged
            case .favorites, .tab: return false
            }
        }
        if !changed.isEmpty { snapshot.reconfigureItems(changed) }
        if !changed.isEmpty || shown.itemIdentifiers != nextItems
            || shown.sectionIdentifiers != snapshot.sectionIdentifiers
        {
            dataSource.apply(
                snapshot, animatingDifferences: previous == next && !UIAccessibility.isReduceMotionEnabled)
        }
        guard next.place != previous?.place, previous != nil || model.startsInOverview && !hasLaidOut else { return }
        model.browser.shownTab.map { scroll(to: $0.id) }
        let places = model.places
        let index = places.firstIndex(of: next.place) ?? 0
        slideIn(forward: index > previous.flatMap { places.firstIndex(of: $0.place) } ?? (index == 0 ? 1 : 0))
    }

    private func makeSnapshot(of listing: Listing) -> NSDiffableDataSourceSnapshot<Section, Item> {
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        func append(_ items: [Item], to section: Section) {
            guard !items.isEmpty else { return }
            snapshot.appendSections([section])
            snapshot.appendItems(items)
        }
        guard let space = model.browser.shownSpace, !listing.isLocked else {
            openTabs = []
            return snapshot
        }
        guard listing.query.isEmpty else {
            openTabs = model.tabs(matching: listing.query)
            append(openTabs.map { .tab($0.id) }, to: .tabs)
            return snapshot
        }
        openTabs = OrbitUnboxedTabListView.openTabs(in: space)
        let saved = OrbitUnboxedTabListView.savedEntries(in: space)
        savedEntries = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if space.shownPins.contains(where: OrbitMobileTokens.isVisibleMobileTab) {
            append([.favorites], to: .favorites)
        }
        append(openTabs.map { .tab($0.id) }, to: .tabs)
        append(saved.map { .saved($0.id) }, to: .saved)
        let others = model.browser.isPrivateBrowsing ? [] : sync?.devices(in: space.id) ?? []
        devices = Dictionary(others.map { ($0.device.id, $0) }, uniquingKeysWith: { first, _ in first })
        for device in others { append(device.tabs.map { .deviceTab($0.id) }, to: .device(device.device.id)) }
        return snapshot
    }

    private func makeDataSource() -> UICollectionViewDiffableDataSource<Section, Item> {
        let card = UICollectionView.CellRegistration<OrbitMobileOverviewCell, UUID> { [unowned self] cell, _, id in
            guard !model.selectedSpaceIsLocked, let tab = openTabsByID[id] else {
                cell.setPrivacyHidden(true)
                return
            }
            cell.show(tab, in: model, host: host) { [weak self] step in self?.moving(id, by: step) }
            if !host.showsCards || host.isLeaving {
                cell.setPrivacyHidden(true)
            }
        }
        let row = UICollectionView.CellRegistration<UICollectionViewCell, Item> { [unowned self] cell, path, item in
            let hidesContent = model.selectedSpaceIsLocked || !host.showsCards
            cell.contentConfiguration =
                hidesContent
                ? nil
                : UIHostingConfiguration {
                    self.row(for: item, in: dataSource.sectionIdentifier(for: path.section))
                }.margins(.all, 0)
            cell.accessibilityElementsHidden = hidesContent || host.isLeaving
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [unowned self] header, _, path in
            let hidesContent = model.selectedSpaceIsLocked || !host.showsCards
            if hidesContent {
                header.contentConfiguration = nil
                header.accessibilityElementsHidden = true
                return
            }
            let device = dataSource.sectionIdentifier(for: path.section).flatMap(device(in:))
            header.contentConfiguration = UIHostingConfiguration {
                Text(device?.heading ?? "Saved").font(.title3.bold())
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
            }.margins(.horizontal, 6).margins(.vertical, 6)
            header.accessibilityElementsHidden = host.isLeaving
        }
        let source = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            collection, path, item in
            if case .tab(let id) = item {
                return collection.dequeueConfiguredReusableCell(using: card, for: path, item: id)
            }
            return collection.dequeueConfiguredReusableCell(using: row, for: path, item: item)
        }
        source.supplementaryViewProvider = { $0.dequeueConfiguredReusableSupplementary(using: header, for: $2) }
        return source
    }

    @ViewBuilder private func row(for item: Item, in section: Section?) -> some View {
        let show = { [host] (id: UUID) in host.close(to: id) }
        switch item {
        case .favorites: OrbitFavoritesGridView(model: model, onSelect: show)
        case .saved(let id):
            if let entry = savedEntries[id], let space = model.browser.shownSpace {
                OrbitMobileTabListRow(entry: entry, model: model, space: space, onSelectTab: show)
            }
        case .deviceTab(let id):
            if let sync, let device = section.flatMap(device(in:)), let tab = device.tabs.first(where: { $0.id == id })
            {
                BrowserDeviceTabRow(
                    tab: tab, deviceName: device.device.name, sync: sync, card: OrbitMobileDeviceTabCard()
                ) { [model, host] url in
                    model.open(url.absoluteString, inNewTab: true)
                    host.close(to: nil)
                }
            }
        case .tab: EmptyView()
        }
    }

    private func device(in section: Section) -> DeviceTabs? {
        if case .device(let id) = section { devices[id] } else { nil }
    }

    // MARK: - Actions - Cards

    func reveal(_ tabID: UUID) {
        setNeedsUpdateProperties()
        updatePropertiesIfNeeded()
        scroll(to: tabID)
    }

    private func scroll(to tabID: UUID) {
        guard let path = dataSource.indexPath(for: .tab(tabID)) else { return }
        collectionView.layoutIfNeeded()
        guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame,
            !collectionView.bounds.inset(by: collectionView.contentInset).contains(frame)
        else { return }
        collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
    }

    func face(of tabID: UUID) -> OrbitMobileCardFace? {
        dataSource.indexPath(for: .tab(tabID)).flatMap(card(at:))?.face
    }
    func card(at path: IndexPath) -> OrbitMobileOverviewCell? {
        collectionView.cellForItem(at: path) as? OrbitMobileOverviewCell
    }
    func tab(at path: IndexPath) -> TabStateModel? {
        guard case .tab(let id) = dataSource.itemIdentifier(for: path) else { return nil }
        return openTabsByID[id]
    }

    private func slideIn(forward: Bool) {
        guard !UIAccessibility.isReduceMotionEnabled,
            host.isAtRest
        else { return }
        let sign: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        collectionView.transform = CGAffineTransform(
            translationX: view.bounds.width * (forward ? 0.3 : -0.3) * sign, y: 0)
        collectionView.alpha = 0
        UIView.animate(springDuration: 0.3, options: .allowUserInteraction) {
            collectionView.transform = .identity
            collectionView.alpha = 1
        }
    }

    // MARK: - Actions - Gestures

    @objc private func closeOverview() { host.close(to: nil) }
    @objc private func stepSpace() {
        guard spaceSwipe.state == .ended, query.isEmpty else { return }
        let sign: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let headed = (spaceSwipe.translation(in: view).x + spaceSwipe.velocity(in: view).x * 0.16) * sign
        if abs(headed) > 72 { model.step(by: headed < 0 ? 1 : -1) }
    }
}

// MARK: - UICollectionViewDelegate

extension OrbitMobileOverviewGridController: UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        tab(at: indexPath) != nil
    }
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        tab(at: indexPath).map { host.close(to: $0.id) }
    }
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        model.tabPictures.prefetch(indexPaths.compactMap { tab(at: $0)?.id })
    }
    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let path = indexPaths.first, let tab = tab(at: path) else { return nil }
        return UIContextMenuConfiguration(identifier: path as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.menu(for: tab, from: self?.card(at: path))
        }
    }
    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        guard let face = card(at: indexPath)?.face else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = face.outline
        return UITargetedPreview(view: face, parameters: parameters)
    }
}

// MARK: - UIGestureRecognizerDelegate

extension OrbitMobileOverviewGridController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        collectionView.indexPathForItem(at: touch.location(in: collectionView)) == nil
    }
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === spaceSwipe else { return true }
        guard query.isEmpty else { return false }
        let velocity = spaceSwipe.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.4
    }
}
