import AppKit
import Observation
import SwiftUI

/// Manages a browser window's toolbar, dividers, and user arrangement across sidebar and Ask panes.
@MainActor
final class BrowserWindowToolbar: NSObject {
    // MARK: - Static Variables

    private static let askItemsWidth: CGFloat = 216
    private static let spacePriority = NSToolbarItem.VisibilityPriority(rawValue: 1)
    private static let restlessFlips = 20
    private static let itemsAfterTransient = [
        "downloads", "share", "activity", "newTab", BrowserToolbarArrangement.askToggle,
    ]

    // MARK: - Variables

    let state: BrowserToolbarState
    private let arrangements: (top: BrowserToolbarArrangement, sidebar: BrowserToolbarArrangement)
    /// The one whose items the toolbar holds, which a change the person makes belongs to. It follows the layout once
    /// that change is kept.
    private var arrangement: BrowserToolbarArrangement
    private let toolbar = NSToolbar(identifier: "browser.\(UUID().uuidString)")
    private weak var window: NSWindow?
    private var observations: [NSKeyValueObservation] = []
    private var windowObservers: [any NSObjectProtocol] = []
    private var needsUpdateWhileHidden = false
    private var popover: BrowserToolbarPopover?
    private weak var sidebarSplit: NSSplitView?
    private weak var askSplit: NSSplitView?
    private var isArranging = true
    private var isUnkept = false
    private var isFollowing = false
    private var visibility: [NSToolbarItem.Identifier: NSKeyValueObservation] = [:]
    private var flips = 0
    private var lastAskArrangementState: (besideAsk: Bool, showsAskItems: Bool)?
    private var lastDressedAskState: (width: CGFloat, appearance: NSAppearance.Name?)?
    private var lastMeasuredPage: ClosedRange<CGFloat>?

    /// Yields 4 pt after repeated overflow oscillations at one width so AppKit settles.
    private var locationWidths: ClosedRange<CGFloat> {
        let widths = state.locationWidths
        return (widths.lowerBound - (flips < Self.restlessFlips ? 0 : 4))...widths.upperBound
    }

    private var askWidth: CGFloat {
        guard let pane = askSplit?.arrangedSubviews.last, askSplit?.window != nil, !pane.isHidden else { return 0 }
        return pane.frame.width
    }

    private var page: ClosedRange<CGFloat> {
        guard let split = sidebarSplit, split.window != nil, let pane = split.arrangedSubviews.first else {
            let width = window?.contentLayoutRect.width ?? BrowserMacWindowKind.browserContentSize.width
            return 0...(width > 0 ? width : BrowserMacWindowKind.browserContentSize.width)
        }
        let start = pane.isHidden ? 0 : max(0, pane.frame.maxX)
        return start...max(start, split.bounds.width - askWidth)
    }

    private var leadingItems: [String] {
        arrangement === arrangements.sidebar ? BrowserToolbarArrangement.sidebarItems : []
    }

    private var shownExtensions: [String] { state.extensions.items.filter(\.isPinned).map(\.id) }

    /// The person's items, with the ones that come and go in front of the buttons that end the toolbar.
    private func shownItems(of arrangement: BrowserToolbarArrangement) -> [String] {
        var items = arrangement.items(showing: shownExtensions)
        // An open sidebar has them at its foot.
        for item in BrowserToolbarItem.transient
        where !state.showsSidebar && item.isShown(state) && !items.contains(item.name) {
            let place = items.firstIndex { Self.itemsAfterTransient.contains($0) }
            items.insert(item.name, at: place ?? items.count)
        }
        return items
    }

    // MARK: - Initializers

    init(
        state: BrowserToolbarState, arrangement: BrowserToolbarArrangement = .shared,
        sidebarArrangement: BrowserToolbarArrangement = .sidebar
    ) {
        self.state = state
        arrangements = (arrangement, sidebarArrangement)
        self.arrangement = state.layout.showsSidebar ? sidebarArrangement : arrangement
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsDisplayModeCustomization = false
        toolbar.allowsUserCustomization = true
        toolbar.centeredItemIdentifiers = [.init(BrowserToolbarArrangement.location)]
        let onChange: (NSToolbar, Any) -> Void = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.itemsChanged() }
        }
        observations = [
            toolbar.observe(\.itemIdentifiers, changeHandler: onChange),
            toolbar.observe(\.customizationPaletteIsRunning, changeHandler: onChange),
        ]
    }

    // MARK: - Actions - Window

    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        observations.append(
            window.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.dressAskItems() }
            })
        let center = NotificationCenter.default
        for name in [
            NSWindow.didDeminiaturizeNotification, NSWindow.didChangeOcclusionStateNotification,
            NSApplication.didUnhideNotification,
        ] {
            let object: Any? = name == NSApplication.didUnhideNotification ? NSApp : window
            windowObservers.append(
                center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.needsUpdateWhileHidden, self.isWindowShown else { return }
                        self.needsUpdateWhileHidden = false
                        self.dressAskItems()
                        self.toolbar.items.forEach(self.fillOverflow)
                    }
                })
        }
        measure(force: true)
        follow()
    }

    private var isWindowShown: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    func attachSplits(from anchor: NSView) {
        guard anchor.window != nil else { return }
        var splits: [NSSplitView] = []
        var current = anchor.superview
        while let view = current, splits.count < 2 {
            if let split = view as? NSSplitView { splits.append(split) }
            current = view.superview
        }
        guard splits.count == 2 else { return }
        let (newAskSplit, newSidebarSplit) = (splits[0], splits[1])
        if newAskSplit !== askSplit || newSidebarSplit !== sidebarSplit {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSSplitView.didResizeSubviewsNotification, object: nil)
            (askSplit, sidebarSplit) = (newAskSplit, newSidebarSplit)
            for split in [newSidebarSplit, newAskSplit] {
                center.addObserver(
                    self, selector: #selector(paneMoved), name: NSSplitView.didResizeSubviewsNotification, object: split
                )
            }
        }
        measure(force: true)
    }

    private func follow() {
        guard window != nil, !isFollowing else { return }
        isFollowing = true
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.isFollowing = false
                self?.follow()
            }
        }
    }

    private func update() {
        isArranging = true
        defer { isArranging = false }
        let shown = state.isShown ? toolbar : nil
        if window?.toolbar !== shown { window?.toolbar = shown }
        if state.isShown { arrange() }
        let items = toolbar.items
        items.forEach(refresh)
        guard isWindowShown else {
            needsUpdateWhileHidden = true
            return
        }
        if items.contains(where: { !$0.isVisible && !$0.isHidden }) {
            Task { items.forEach(fillOverflow) }
        }
        measure()
        let roundedAskWidth = askWidth > 0 ? max(1, askWidth.rounded()) : 0
        let nextDress = (width: roundedAskWidth, appearance: window?.effectiveAppearance.name)
        let shouldDress =
            lastDressedAskState.map {
                (nextDress.width > 0 && $0 != nextDress) || (nextDress.width == 0 && $0.width > 0)
            } ?? (nextDress.width > 0)
        if shouldDress { dressAskItems() } else { lastDressedAskState = nextDress }
        if let popover {
            let kind = BrowserToolbarItem.named(popover.name, in: state)
            if kind?.isShown(state) != true || kind?.isEnabled(state) != true { popover.close() }
        }
    }

    /// Keeps Ask shrinking before the page so the page's buttons stay out of overflow.
    private func limitPage() {
        guard let panes = (askSplit?.delegate as? NSSplitViewController)?.splitViewItems,
            let page = panes.first, let ask = panes.last
        else { return }
        let width = state.isShown ? state.minimumPageWidth : NSSplitViewItem.unspecifiedDimension
        if page.minimumThickness != width { page.minimumThickness = width }
        if ask.collapseBehavior != .useConstraints { ask.collapseBehavior = .useConstraints }
    }

    /// Keeps items above Ask in the window's appearance while the rest follow the page color.
    private func dressAskItems() {
        guard let window, let bar = window.standardWindowButton(.closeButton)?.superview?.superview else { return }
        let roundedAskWidth = askWidth > 0 ? max(1, askWidth.rounded()) : 0
        lastDressedAskState = (width: roundedAskWidth, appearance: window.effectiveAppearance.name)
        let page = page
        let shouldReset = askWidth == 0
        func dress(_ view: NSView) {
            for part in view.subviews {
                if shouldReset {
                    if part.appearance != nil { part.appearance = nil }
                    if !part.subviews.isEmpty { dress(part) }
                    continue
                }
                let place = part.convert(part.bounds, to: nil)
                let isOverAsk = place.minX >= page.upperBound
                let own = isOverAsk ? window.effectiveAppearance : nil
                if part.appearance != own { part.appearance = own }
                if !isOverAsk, place.maxX > page.upperBound { dress(part) }
            }
        }
        dress(bar)
    }

    private func refresh(_ item: NSToolbarItem) {
        if item.itemIdentifier == .space {
            if item === toolbar.items.dropLast().last,
                toolbar.items.last?.itemIdentifier.rawValue == BrowserToolbarArrangement.askToggle,
                item.isHidden == state.hasAsk
            {
                withoutAnimation { item.isHidden = !state.hasAsk }
            }
            // Keep spaces out of overflow longer than standard items so layout does not oscillate.
            if item.visibilityPriority != Self.spacePriority { item.visibilityPriority = Self.spacePriority }
            return
        }
        guard let kind = BrowserToolbarItem.named(item.itemIdentifier.rawValue, in: state) else { return }
        kind.refreshTitle(of: item)
        // Observe action artwork here. The deferred overflow callback runs outside observation tracking.
        if kind.icon != nil, let row = item.menuFormRepresentation {
            row.image = kind.overflowImage(in: state)
        }
        let isHidden = !kind.isShown(state)
        if item.isHidden != isHidden { withoutAnimation { item.isHidden = isHidden } }
        (item.view as? BrowserToolbarLocationHost)?.fit(locationWidths)
        let isEnabled = state.setupCompleted && (item.view != nil || kind.isEnabled(state))
        if item.isEnabled != isEnabled { item.isEnabled = isEnabled }
    }

    // MARK: - Actions - Arrangement

    private func arrange() {
        // Read before the guard, so that `update()` hears of the next change even while the person makes one.
        let next = state.layout.showsSidebar ? arrangements.sidebar : arrangements.top
        let items = shownItems(of: next)
        guard !toolbar.customizationPaletteIsRunning, !isUnkept else { return }
        arrangement = next
        let width = askWidth
        let shown =
            leadingItems
            + BrowserToolbarArrangement.dividing(
                items, besideAsk: width >= BrowserToolbarArrangement.dividingWidth(for: items),
                showingAskItems: width >= Self.askItemsWidth)
        guard toolbar.itemIdentifiers.map(\.rawValue) != shown else { return }
        let wasArranging = isArranging
        isArranging = true
        withoutAnimation {
            toolbar.itemIdentifiers = shown.map { .init($0) }
            toolbar.items.forEach(refresh)
        }
        isArranging = wasArranging
    }

    /// Suppresses AppKit's insertion animations while panes slide without touching hosted SwiftUI views.
    private func withoutAnimation(_ change: () -> Void) {
        change()
        guard let bar = window?.standardWindowButton(.closeButton)?.superview?.superview else { return }
        bar.layoutSubtreeIfNeeded()
        func settle(_ view: NSView) {
            if view is any BrowserToolbarHostedView { return }
            view.layer?.removeAllAnimations()
            view.subviews.forEach(settle)
        }
        settle(bar)
    }

    private func measure(force: Bool = false) {
        let current = page
        let lower = current.lowerBound.rounded()
        let upper = max(lower, current.upperBound.rounded())
        let rounded = lower...upper
        let didChange =
            lastMeasuredPage.map {
                abs($0.lowerBound - rounded.lowerBound) >= 1
                    || abs($0.upperBound - rounded.upperBound) >= 1
            } ?? true
        if didChange {
            flips = 0
            lastMeasuredPage = rounded
            // Write directly so `update()`'s observation scope never subscribes to `state.page`.
            state.page = rounded
        }
        if force || didChange {
            let widths = locationWidths
            for item in toolbar.items { (item.view as? BrowserToolbarLocationHost)?.fit(widths) }
        }
        limitPage()
    }

    private func fillOverflow(_ item: NSToolbarItem) {
        guard window?.isVisible == true, !item.isVisible, !item.isHidden, let row = item.menuFormRepresentation
        else { return }
        BrowserToolbarItem.named(item.itemIdentifier.rawValue, in: state)?.fill(row, in: state)
    }

    private func itemFlipped(_ item: NSToolbarItem) {
        flips += 1
        Task { fillOverflow(item) }
        if flips == Self.restlessFlips { Task { measure(force: true) } }
    }

    @objc private func paneMoved() {
        guard state.isShown else { return }
        measure()
        let width = askWidth
        let items = arrangement.items(showing: shownExtensions)
        let nextState = (width >= BrowserToolbarArrangement.dividingWidth(for: items), width >= Self.askItemsWidth)
        if lastAskArrangementState.map({ $0 != nextState }) ?? true {
            lastAskArrangementState = nextState
            Task {
                guard state.isShown else { return }
                arrange()
                dressAskItems()
            }
        } else if width == 0, lastDressedAskState?.width ?? 0 > 0 {
            dressAskItems()
        }
    }

    private func itemsChanged() {
        guard !isArranging, !isUnkept else { return }
        isUnkept = true
        Task {
            isUnkept = false
            guard !toolbar.customizationPaletteIsRunning else { return }
            keepItems()
        }
    }

    private func keepItems() {
        let items = BrowserToolbarArrangement.items(
            in: toolbar.itemIdentifiers.map(\.rawValue), keeping: arrangement.items(showing: shownExtensions))
        arrangement.keep(items)
        let extensions = state.extensions
        let changed = extensions.items.filter { $0.isPinned != items.contains($0.id) }
        extensions.setPinned(true, changed.filter { !$0.isPinned }.map(\.extensionID))
        extensions.setPinned(false, changed.filter(\.isPinned).map(\.extensionID))
        arrange()
        toolbar.items.forEach(refresh)
    }

    // MARK: - Actions - Items

    @objc func press(_ sender: Any) {
        guard state.setupCompleted else { return }
        let raw = (sender as? NSToolbarItem)?.itemIdentifier.rawValue ?? (sender as? NSMenuItem)?.representedObject
        guard let name = raw as? String, let kind = BrowserToolbarItem.named(name, in: state) else { return }
        guard let popover = kind.popover, let item = toolbar.items.first(where: { $0.itemIdentifier.rawValue == name })
        else {
            kind.perform?(state)
            return
        }
        if popover.opens(state) {
            self.popover = BrowserToolbarPopover(popover, of: item, state: state) { [weak self] in self?.popover = nil }
        }
    }
}

// MARK: - NSMenuItemValidation

extension BrowserWindowToolbar: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard state.setupCompleted else { return false }
        return (menuItem.representedObject as? String).flatMap { BrowserToolbarItem.named($0, in: state) }?.isEnabled(
            state)
            ?? false
    }
}

// MARK: - NSToolbarDelegate

extension BrowserWindowToolbar: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        (leadingItems + arrangement.initial).map { .init($0) }
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let spaces: [NSToolbarItem.Identifier] = [.space, .flexibleSpace]
        return toolbarDefaultItemIdentifiers(toolbar).filter { !spaces.contains($0) }
            + arrangement.optional.map { .init($0) }
            + state.extensions.items.map { .init($0.id) } + spaces
    }
    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        let names =
            [BrowserToolbarArrangement.location] + BrowserToolbarArrangement.askItems
            + BrowserToolbarArrangement.sidebarItems
        return Set(names.map { .init($0) } + [.inspectorTrackingSeparator])
    }

    func toolbar(_ toolbar: NSToolbar, itemIdentifier: NSToolbarItem.Identifier, canBeInsertedAt index: Int) -> Bool {
        guard index != NSNotFound else { return true }
        let ids = toolbar.itemIdentifiers
        let start = ids.firstIndex(of: .sidebarTrackingSeparator).map { $0 + 1 } ?? 0
        return (start...(ids.firstIndex(of: .inspectorTrackingSeparator) ?? ids.count)).contains(index)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar isInserted: Bool
    ) -> NSToolbarItem? {
        let item = BrowserToolbarItem.named(identifier.rawValue, in: state)?.make(for: self, inPalette: !isInserted)
        guard isInserted, let item else { return item }
        refresh(item)
        visibility[identifier] = item.observe(\.isVisible) { [weak self] item, _ in
            MainActor.assumeIsolated { self?.itemFlipped(item) }
        }
        return item
    }
}
