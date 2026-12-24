import SwiftUI
import UIKit

/// A Space's tabs in the tab overview, as Safari shows them on iOS and iPadOS
/// 27: the favorites, a card for each open tab, and the saved tabs and other
/// devices' under them.
///
/// It follows the browser itself while the overview is up, so its items change
/// only when the Space's do, and never while a finger brings the overview up.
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

    /// Whose tabs the cards are, which others replace without moving any.
    private struct Listing: Equatable {
        let place: MobileTabsPlace
        let isLocked: Bool
        let query: String
    }

    // MARK: - Variables

    let model: MobileBrowserRootModel
    var sync: BrowserSync?
    /// What the person looks for among the tabs, or nothing.
    var query = "" { didSet { if query != oldValue { setNeedsUpdateProperties() } } }
    /// What the bars and the window's edges cover.
    var insets = EdgeInsets() { didSet { if insets != oldValue { inset() } } }
    /// Whether a finger has a card, whose place the others keep.
    var isDragging = false { didSet { if !isDragging { setNeedsUpdateProperties() } } }

    private(set) lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private(set) lazy var dataSource = makeDataSource()
    private(set) var openTabs: [TabStateModel] = []
    private var savedEntries: [UUID: OrbitMobileTabListRow.Entry] = [:]
    private var devices: [UUID: DeviceTabs] = [:]
    private var listing: Listing?
    private var hasLaidOut = false

    private lazy var backgroundTap = UITapGestureRecognizer(target: self, action: #selector(closeOverview))
    private lazy var spaceSwipe = UIPanGestureRecognizer(target: self, action: #selector(stepSpace))

    // MARK: - Initializers

    init(model: MobileBrowserRootModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Actions - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        // SwiftUI lays out the view around it, which leaves the cards free to move and scale.
        collectionView.frame = view.bounds
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(collectionView)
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
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !hasLaidOut, collectionView.bounds.width > 0, collectionView.numberOfSections > 0 else { return }
        hasLaidOut = true
        model.browser.shownTab.map { scroll(to: $0.id) }
    }

    private func inset() {
        // The layout keeps clear of the sides by itself.
        let covered = UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0)
        collectionView.contentInset = covered
        collectionView.verticalScrollIndicatorInsets = covered
    }

    // MARK: - Actions - Tabs

    override func updateProperties() {
        super.updateProperties()
        let phase = model.overview.phase
        collectionView.isHidden = phase == .closed
        guard phase != .closed else {
            listing = nil
            return
        }
        guard !isDragging else { return }
        let next = Listing(
            place: model.place, isLocked: model.selectedSpaceIsLocked,
            query: query.trimmingCharacters(in: .whitespacesAndNewlines))
        let previous = listing
        listing = next

        let (entries, elsewhere) = (savedEntries, devices)
        var snapshot = makeSnapshot(of: next)
        let shown = dataSource.snapshot()
        // A card follows its own tab, but a row is made for what it holds.
        let changed = snapshot.itemIdentifiers.filter { item in
            switch item {
            case .saved(let id): entries[id] != nil && entries[id] != savedEntries[id]
            case .deviceTab: elsewhere != devices
            case .favorites, .tab: false
            }
        }.filter { shown.indexOfItem($0) != nil }
        snapshot.reconfigureItems(changed)
        if !changed.isEmpty || shown.itemIdentifiers != snapshot.itemIdentifiers
            || shown.sectionIdentifiers != snapshot.sectionIdentifiers
        {
            dataSource.apply(
                snapshot, animatingDifferences: previous == next && !UIAccessibility.isReduceMotionEnabled)
        }
        guard next.place != previous?.place, previous != nil || model.startsInOverview && !hasLaidOut else { return }
        model.browser.shownTab.map { scroll(to: $0.id) }
        // Private Browsing comes before every Space, and a window that starts with its tabs up came from there or goes there.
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
        openTabs = []
        guard let space = model.browser.shownSpace, !listing.isLocked else { return snapshot }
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
            guard let tab = openTabs.first(where: { $0.id == id }) else { return }
            cell.show(tab, in: model) { [weak self] step in self?.moving(id, by: step) }
        }
        let row = UICollectionView.CellRegistration<UICollectionViewCell, Item> { [unowned self] cell, path, item in
            cell.contentConfiguration = UIHostingConfiguration {
                row(for: item, in: dataSource.sectionIdentifier(for: path.section))
            }.margins(.all, 0)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewCell>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [unowned self] header, _, path in
            let device = dataSource.sectionIdentifier(for: path.section).flatMap(device(in:))
            header.contentConfiguration = UIHostingConfiguration {
                Text(device?.heading ?? "Saved").font(.title3.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }.margins(.horizontal, 6).margins(.vertical, 6)
        }
        let source = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            collection, path, item in
            if case .tab(let id) = item {
                return collection.dequeueConfiguredReusableCell(using: card, for: path, item: id)
            }
            return collection.dequeueConfiguredReusableCell(using: row, for: path, item: item)
        }
        source.supplementaryViewProvider = { collection, _, path in
            collection.dequeueConfiguredReusableSupplementary(using: header, for: path)
        }
        return source
    }

    /// The rows the sidebar and the Mac's list of other devices' tabs are made of, menus and all.
    @ViewBuilder
    private func row(for item: Item, in section: Section?) -> some View {
        let show = { [model] (id: UUID) in model.overview.close(to: id) }
        switch item {
        case .favorites:
            OrbitFavoritesGridView(model: model, onSelect: show)
        case .saved(let id):
            if let entry = savedEntries[id], let space = model.browser.shownSpace {
                OrbitMobileTabListRow(entry: entry, model: model, space: space, onSelectTab: show)
            }
        case .deviceTab(let id):
            if let sync, let device = section.flatMap(device(in:)), let tab = device.tabs.first(where: { $0.id == id })
            {
                BrowserDeviceTabRow(
                    tab: tab, deviceName: device.device.name, sync: sync, card: OrbitMobileDeviceTabCard()
                ) { [model] url in
                    model.open(url.absoluteString, inNewTab: true)
                    model.overview.close()
                }
            }
        case .tab: EmptyView()
        }
    }

    private func device(in section: Section) -> DeviceTabs? {
        if case .device(let id) = section { devices[id] } else { nil }
    }

    // MARK: - Actions - Cards

    /// Brings the tab's card on screen, for the page to go to or come from.
    func reveal(_ tabID: UUID) {
        setNeedsUpdateProperties()
        updatePropertiesIfNeeded()
        scroll(to: tabID)
    }

    private func scroll(to tabID: UUID) {
        collectionView.layoutIfNeeded()
        guard let path = dataSource.indexPath(for: .tab(tabID)),
            let frame = collectionView.layoutAttributesForItem(at: path)?.frame,
            !collectionView.bounds.inset(by: collectionView.contentInset).contains(frame)
        else { return }
        collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
        collectionView.layoutIfNeeded()
    }

    /// The face of the tab's card, when it is on screen.
    func face(of tabID: UUID) -> OrbitMobileCardFace? {
        dataSource.indexPath(for: .tab(tabID)).flatMap(card(at:))?.face
    }

    func card(at path: IndexPath) -> OrbitMobileOverviewCell? {
        collectionView.cellForItem(at: path) as? OrbitMobileOverviewCell
    }

    func tab(at path: IndexPath) -> TabStateModel? {
        guard case .tab(let id) = dataSource.itemIdentifier(for: path) else { return nil }
        return openTabs.first { $0.id == id }
    }

    /// Brings another Space's tabs in from the side it is on.
    private func slideIn(forward: Bool) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        collectionView.transform = CGAffineTransform(translationX: view.bounds.width * (forward ? 0.3 : -0.3), y: 0)
        collectionView.alpha = 0
        UIView.animate(springDuration: 0.3, options: .allowUserInteraction) {
            collectionView.transform = .identity
            collectionView.alpha = 1
        }
    }

    // MARK: - Actions - Gestures

    @objc private func closeOverview() { model.overview.close() }

    @objc private func stepSpace() {
        guard spaceSwipe.state == .ended, query.isEmpty else { return }
        let headed = spaceSwipe.translation(in: view).x + spaceSwipe.velocity(in: view).x * 0.16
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
        tab(at: indexPath).map { model.overview.close(to: $0.id) }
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
    /// What is beside the cards takes a tap or a swipe of its own.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        collectionView.indexPathForItem(at: touch.location(in: collectionView)) == nil
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === spaceSwipe else { return true }
        let velocity = spaceSwipe.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.4
    }
}
