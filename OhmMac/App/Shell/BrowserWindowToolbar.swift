import AppKit
import Observation
import SwiftUI

/// The toolbar of one browser window. It shows the person's arrangement and keeps what they change in it.
///
/// The toolbar divides where the sidebar ends and where Ask begins, so the person's items stay above the page and
/// move with it. Nothing changes its place for that: the divider beside the sidebar is always there, and the one
/// beside Ask comes once Ask's edge has passed the button that opened it.
@MainActor
final class BrowserWindowToolbar: NSObject {
    // MARK: - Types

    /// What of the toolbar a window shows.
    enum Style {
        case items
        /// Only the title bar's height, which centers the window's buttons above a sidebar.
        case titleBar
        case none
    }

    // MARK: - Static Variables

    /// How wide Ask is once its own items fit above it beside the button that closes it.
    private static let askItemsWidth: CGFloat = 180
    /// Spaces leave the toolbar after the buttons that may, which have the standard priority.
    private static let spacePriority = NSToolbarItem.VisibilityPriority(rawValue: 1)
    /// More than any change makes buttons come and go at one width.
    private static let restlessFlips = 20

    // MARK: - Variables

    let state: BrowserToolbarState
    private let arrangement: BrowserToolbarArrangement
    private let toolbar = NSToolbar(identifier: "browser.\(UUID().uuidString)")
    private let titleBar = NSToolbar(identifier: "browser.titleBar.\(UUID().uuidString)")
    private weak var window: NSWindow?
    private var observations: [NSKeyValueObservation] = []
    private var popover: BrowserToolbarPopover?
    /// The splits the sidebar and Ask open in, which the dividers follow.
    private weak var sidebarSplit: NSSplitView?
    private weak var askSplit: NSSplitView?
    private var settling: Task<Void, Never>?
    /// Whether what changes in the toolbar is Ohm's doing. AppKit puts the default items in a new toolbar
    /// before anything else, which is never the person's.
    private var isArranging = true
    /// Whether the person changed something the arrangement doesn't have yet.
    private var isUnkept = false
    private var isFollowing = false
    private var visibility: [NSToolbarItem.Identifier: NSKeyValueObservation] = [:]
    /// How often a button went to the overflow menu or came back while the page was as wide as it is.
    private var flips = 0
    /// Last Ask divider threshold state, so pane resizes only re-arrange when a threshold flips.
    private var lastAskArrangementState: (besideAsk: Bool, showsAskItems: Bool)?
    /// Last appearance/Ask width applied to toolbar items, avoiding recursive titlebar walks when unchanged.
    private var lastDressedAskState: (width: CGFloat, appearance: NSAppearance.Name?)?
    /// Whether the window's split views still need to be located.
    var needsSplits: Bool {
        state.style == .items && (askSplit?.window == nil || sidebarSplit?.window == nil)
    }

    /// How narrow and how wide the address field may be. AppKit takes the last button before a divider out for want
    /// of a point or two, finds that it fits, and puts it back, in every layout from then on. A field that gives up a
    /// little more ends that.
    private var locationWidths: ClosedRange<CGFloat> {
        let widths = state.locationWidths
        return (widths.lowerBound - (flips < Self.restlessFlips ? 0 : 4))...widths.upperBound
    }

    /// How much of Ask shows now, as it slides in and out.
    private var askWidth: CGFloat {
        guard let pane = askSplit?.arrangedSubviews.last, askSplit?.window != nil, !pane.isHidden else { return 0 }
        return pane.frame.width
    }

    /// Where the page is between the panes now.
    private var page: ClosedRange<CGFloat>? {
        guard let split = sidebarSplit, split.window != nil, let pane = split.arrangedSubviews.first else { return nil }
        let start = pane.isHidden ? 0 : max(0, pane.frame.maxX)
        return start...max(start, split.bounds.width - askWidth)
    }

    /// Whether the sidebar has slid all the way in.
    private var hasSidebar: Bool {
        guard let pane = sidebarSplit?.arrangedSubviews.first, sidebarSplit?.window != nil, !pane.isHidden
        else { return false }
        return pane.frame.minX > -4
    }

    private var shownExtensions: [String] { state.extensions.items.filter(\.isPinned).map(\.id) }

    // MARK: - Initializers

    init(state: BrowserToolbarState, arrangement: BrowserToolbarArrangement = .shared) {
        self.state = state
        self.arrangement = arrangement
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        // As text, the address field would be a word.
        toolbar.allowsDisplayModeCustomization = false
        toolbar.allowsUserCustomization = true
        toolbar.centeredItemIdentifiers = [.init(BrowserToolbarArrangement.location)]
        observations = [
            toolbar.observe(\.itemIdentifiers) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.itemsChanged() }
            },
            toolbar.observe(\.customizationPaletteIsRunning) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.itemsChanged() }
            },
        ]
    }

    // MARK: - Actions - Window

    /// Shows the toolbar in `window` from now on, and follows what it depends on.
    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        observations.append(
            window.observe(\.effectiveAppearance) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.dressAskItems() }
            })
        follow()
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

    /// Shows what the state and the arrangement say now, touching only what is different.
    private func update() {
        isArranging = true
        defer { isArranging = false }
        let shown: NSToolbar? =
            switch state.style {
            case .items: toolbar
            case .titleBar: titleBar
            case .none: nil
            }
        if window?.toolbar !== shown { window?.toolbar = shown }
        if state.style == .items {
            if needsSplits { findSplits() }
            arrange(arrangement.items(showing: shownExtensions))
        }
        let items = toolbar.items
        for item in items { refresh(item) }
        if window?.isVisible == true, items.contains(where: { !$0.isVisible && !$0.isHidden }) {
            Task { items.forEach(fillOverflow) }
        }
        limitPage()
        let currentAskWidth = askWidth
        let appearanceName = window?.effectiveAppearance.name
        let hadAsk = (lastDressedAskState?.width ?? 0) > 0
        if (currentAskWidth > 0
            && (lastDressedAskState?.width != currentAskWidth || lastDressedAskState?.appearance != appearanceName))
            || (currentAskWidth == 0 && hadAsk)
        {
            lastDressedAskState = (currentAskWidth, appearanceName)
            dressAskItems()
        } else if lastDressedAskState == nil {
            lastDressedAskState = (currentAskWidth, appearanceName)
        }
        // What it shows is gone, or its Space has locked.
        if let popover {
            let kind = BrowserToolbarItem.named(popover.name, in: state)
            if kind?.isShown(state) != true || kind?.isEnabled(state) != true { popover.close() }
        }
    }

    /// Lets Ask give up its width before the page above which the address field is, and take its room from the
    /// page as it opens. By default AppKit widens the content past a narrow window's edges for that, and the
    /// sidebar's button goes to the overflow menu until it is done.
    private func limitPage() {
        guard let panes = (askSplit?.delegate as? NSSplitViewController)?.splitViewItems, let page = panes.first,
            let ask = panes.last
        else { return }
        let width =
            state.style == .items
            ? BrowserToolbarState.minimumPageWidth(besideSidebar: state.showsSidebar)
            : NSSplitViewItem.unspecifiedDimension
        if page.minimumThickness != width { page.minimumThickness = width }
        if ask.collapseBehavior != .useConstraints { ask.collapseBehavior = .useConstraints }
    }

    /// Keeps what is over Ask in the window's own appearance. The rest of the bar follows the page's color.
    private func dressAskItems() {
        guard let page, let window, let bar = window.standardWindowButton(.closeButton)?.superview?.superview
        else { return }
        let width = askWidth
        let shouldReset = width == 0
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
        // The space that sets the Ask button apart has nothing to set apart where a window has no Ask.
        if item.itemIdentifier == .space, item === toolbar.items.dropLast().last,
            toolbar.items.last?.itemIdentifier.rawValue == BrowserToolbarArrangement.askToggle
        {
            if item.isHidden == state.hasAsk { withoutAnimation { item.isHidden = !state.hasAsk } }
        }
        // The first to go for want of room otherwise, a space leaves enough for everything to fit again, and comes
        // back, in every layout from then on.
        if item.itemIdentifier == .space {
            if item.visibilityPriority != Self.spacePriority { item.visibilityPriority = Self.spacePriority }
            return
        }
        guard let kind = BrowserToolbarItem.named(item.itemIdentifier.rawValue, in: state) else { return }
        let isHidden = !kind.isShown(state)
        if item.isHidden != isHidden { withoutAnimation { item.isHidden = isHidden } }
        (item.view as? BrowserToolbarLocationHost)?.fit(locationWidths)
        guard item.view == nil else { return }
        let isEnabled = kind.isEnabled(state)
        if item.isEnabled != isEnabled { item.isEnabled = isEnabled }
    }

    // MARK: - Actions - Arrangement

    private func arrange(_ items: [String]) {
        guard !toolbar.customizationPaletteIsRunning, !isUnkept else { return }
        let width = askWidth
        let shown = BrowserToolbarArrangement.dividing(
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

    /// Changes items in place. AppKit grows a new item from a dot, on its own time, while the pane it belongs to
    /// slides.
    private func withoutAnimation(_ change: () -> Void) {
        change()
        guard let bar = window?.standardWindowButton(.closeButton)?.superview?.superview else { return }
        bar.layoutSubtreeIfNeeded()
        func settle(_ view: NSView) {
            view.layer?.removeAllAnimations()
            view.subviews.forEach(settle)
        }
        settle(bar)
    }

    /// Finds the splits in the window's content, the sidebar's around Ask's, once the content has them.
    func findSplits() {
        guard state.style == .items, askSplit?.window == nil || sidebarSplit?.window == nil,
            let content = window?.contentView
        else { return }
        var views = [content]
        var splits: [NSSplitView] = []
        while let view = views.first, splits.count < 2 {
            views.removeFirst()
            if let split = view as? NSSplitView { splits.append(split) }
            views += view.subviews
        }
        guard splits.count == 2 else { return }
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSSplitView.didResizeSubviewsNotification, object: nil)
        (sidebarSplit, askSplit) = (splits[0], splits[1])
        fitLocation()
        state.set(\.hasSidebar, hasSidebar)
        for split in splits {
            center.addObserver(
                self, selector: #selector(paneMoved), name: NSSplitView.didResizeSubviewsNotification, object: split)
        }
    }

    /// Keeps the address field to the page as a pane moves, in the same layout. A moment later it would be too
    /// wide for what is left, and go to the overflow menu and back.
    private func fitLocation() {
        guard let page else { return }
        if state.page != page { flips = 0 }
        state.set(\.page, page)
        for item in toolbar.items { (item.view as? BrowserToolbarLocationHost)?.fit(locationWidths) }
    }

    /// Readies what stands for `item` in the overflow menu, once it is there. Before the window shows, every item
    /// counts as out of sight.
    private func fillOverflow(_ item: NSToolbarItem) {
        guard window?.isVisible == true, !item.isVisible, !item.isHidden, let row = item.menuFormRepresentation else {
            return
        }
        BrowserToolbarItem.named(item.itemIdentifier.rawValue, in: state)?.fill(row, in: state)
    }

    private func itemFlipped(_ item: NSToolbarItem) {
        flips += 1
        Task { fillOverflow(item) }
        // What comes back from the overflow menu as a pane moves is there at once.
        if settling != nil { Task { withoutAnimation {} } }
        // The toolbar is in the middle of its own layout here.
        if flips == Self.restlessFlips { Task { fitLocation() } }
    }

    @objc private func paneMoved() {
        if state.style == .items {
            fitLocation()
            let width = askWidth
            let items = arrangement.items(showing: shownExtensions)
            let nextState = (
                besideAsk: width >= BrowserToolbarArrangement.dividingWidth(for: items),
                showsAskItems: width >= Self.askItemsWidth
            )
            if lastAskArrangementState.map({ $0 != nextState }) ?? true {
                lastAskArrangementState = nextState
                // The split is in the middle of its own layout here.
                Task { if state.style == .items { arrange(items) } }
            }
        }
        // A pane has its whole width for a moment before it starts to slide in.
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            settling = nil
            state.set(\.hasSidebar, hasSidebar)
        }
    }

    /// The person moved, added or removed an item, or finished customizing.
    private func itemsChanged() {
        guard !isArranging, !isUnkept else { return }
        isUnkept = true
        // A toolbar changes its items one at a time, and still counts the palette as open as it closes.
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
        arrange(arrangement.items(showing: shownExtensions))
        for item in toolbar.items { refresh(item) }
    }

    // MARK: - Actions - Items

    @objc func press(_ sender: Any) {
        let name = (sender as? NSToolbarItem)?.itemIdentifier.rawValue ?? (sender as? NSMenuItem)?.representedObject
        guard let name = name as? String, let kind = BrowserToolbarItem.named(name, in: state) else { return }
        guard let popover = kind.popover, let item = toolbar.items.first(where: { $0.itemIdentifier.rawValue == name })
        else {
            kind.perform?(state)
            return
        }
        guard popover.opens(state) else { return }
        self.popover = BrowserToolbarPopover(popover, of: item, state: state) { [weak self] in self?.popover = nil }
    }
}

// MARK: - NSMenuItemValidation

extension BrowserWindowToolbar: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        (menuItem.representedObject as? String).flatMap { BrowserToolbarItem.named($0, in: state) }?.isEnabled(state)
            ?? false
    }
}

// MARK: - NSToolbarDelegate

extension BrowserWindowToolbar: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        BrowserToolbarArrangement.initial.map { .init($0) }
    }

    /// Ask's own items are not the person's to arrange.
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let spaces: [NSToolbarItem.Identifier] = [.space, .flexibleSpace]
        let own = toolbarDefaultItemIdentifiers(toolbar).filter { !spaces.contains($0) }
        return own + state.extensions.items.map { .init($0.id) } + spaces
    }

    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        let names = [BrowserToolbarArrangement.location] + BrowserToolbarArrangement.askItems
        return Set(names.map { .init($0) } + [.sidebarTrackingSeparator, .inspectorTrackingSeparator])
    }

    func toolbar(
        _ toolbar: NSToolbar, itemIdentifier: NSToolbarItem.Identifier, canBeInsertedAt index: Int
    ) -> Bool {
        guard index != NSNotFound else { return true }
        let identifiers = toolbar.itemIdentifiers
        let first = identifiers.firstIndex(of: .sidebarTrackingSeparator).map { $0 + 1 } ?? 0
        let last = identifiers.firstIndex(of: .inspectorTrackingSeparator) ?? identifiers.count
        return first...max(first, last) ~= index
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar isInserted: Bool
    ) -> NSToolbarItem? {
        let item = BrowserToolbarItem.named(identifier.rawValue, in: state)?.make(for: self, inPalette: !isInserted)
        if isInserted, let item {
            refresh(item)
            visibility[identifier] = item.observe(\.isVisible) { [weak self] item, _ in
                MainActor.assumeIsolated { self?.itemFlipped(item) }
            }
        }
        return item
    }
}
