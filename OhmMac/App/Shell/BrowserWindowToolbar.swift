import AppKit
import Observation
import SwiftUI

/// The toolbar of one browser window. It shows the person's arrangement and keeps what they change in it.
///
/// While Ask is open beside the page, the toolbar divides where Ask begins: the person's items stay above
/// the page and move with it, and Ask's own sit above Ask, with the button that closes it at the far end.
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

    // MARK: - Variables

    let state: BrowserToolbarState
    private let arrangement: BrowserToolbarArrangement
    private let toolbar = NSToolbar(identifier: "browser.\(UUID().uuidString)")
    private let titleBar = NSToolbar(identifier: "browser.titleBar.\(UUID().uuidString)")
    private weak var window: NSWindow?
    private var observations: [NSKeyValueObservation] = []
    private var popover: BrowserToolbarPopover?
    /// The split Ask opens in, which the divider follows.
    private weak var askSplit: NSSplitView?
    private var hasInlineTabs: Bool
    /// Whether what changes in the toolbar is Ohm's doing. AppKit puts the default items in a new toolbar
    /// before anything else, which is never the person's.
    private var isArranging = true
    /// Whether the person changed something the arrangement doesn't have yet.
    private var isUnkept = false
    private var isFollowing = false

    /// How much of Ask shows now, as it slides in and out.
    private var askWidth: CGFloat {
        guard let pane = askSplit?.arrangedSubviews.last, askSplit?.window != nil, !pane.isHidden else { return 0 }
        return pane.frame.width
    }

    private var shownExtensions: [String] { state.extensions.items.filter(\.isPinned).map(\.id) }

    // MARK: - Initializers

    init(state: BrowserToolbarState, arrangement: BrowserToolbarArrangement = .shared) {
        self.state = state
        self.arrangement = arrangement
        hasInlineTabs = state.layout.inline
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
        if hasInlineTabs != state.layout.inline {
            // An item keeps the glass it came with.
            hasInlineTabs = state.layout.inline
            toolbar.removeItem(identifier: .init(BrowserToolbarArrangement.location))
        }
        let items = arrangement.items(showing: shownExtensions)
        if state.style == .items { arrange(items) }
        for item in toolbar.items { refresh(item) }
        // What it shows is gone, or its Space has locked.
        if let popover, BrowserToolbarItem.named(popover.name, in: state)?.isShown(state) != true { popover.close() }
    }

    private func refresh(_ item: NSToolbarItem) {
        guard let kind = BrowserToolbarItem.named(item.itemIdentifier.rawValue, in: state) else { return }
        let isHidden = !kind.isShown(state)
        if item.isHidden != isHidden { item.isHidden = isHidden }
        (item.view as? BrowserToolbarLocationHost)?.fit(state.locationWidths)
        guard item.view == nil else { return }
        let isEnabled = kind.isEnabled(state)
        if item.isEnabled != isEnabled { item.isEnabled = isEnabled }
    }

    // MARK: - Actions - Arrangement

    private func arrange(_ items: [String]) {
        guard !toolbar.customizationPaletteIsRunning, !isUnkept else { return }
        let width = askWidth
        let isDivided = state.showsAsk || width > 1
        let shown =
            isDivided
            ? BrowserToolbarArrangement.dividing(items, room: width >= Self.askItemsWidth) : items
        guard toolbar.itemIdentifiers.map(\.rawValue) != shown else { return }
        let wasArranging = isArranging
        isArranging = true
        toolbar.itemIdentifiers = shown.map { .init($0) }
        isArranging = wasArranging
        if isDivided { followAsk() }
    }

    /// Finds the split the divider follows. The items keep up with it on their own; only Ask's own come
    /// once there is room, and the divider goes once Ask has slid away.
    private func followAsk() {
        let divider = toolbar.items.lazy.compactMap { $0 as? NSTrackingSeparatorToolbarItem }.first
        guard let split = divider?.splitView, split !== askSplit else { return }
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSSplitView.didResizeSubviewsNotification, object: askSplit)
        askSplit = split
        center.addObserver(
            self, selector: #selector(askMoved), name: NSSplitView.didResizeSubviewsNotification, object: split)
    }

    @objc private func askMoved() {
        // The split is in the middle of its own layout here.
        Task { if state.style == .items { arrange(arrangement.items(showing: shownExtensions)) } }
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
        return Set(names.map { .init($0) } + [.inspectorTrackingSeparator])
    }

    func toolbar(
        _ toolbar: NSToolbar, itemIdentifier: NSToolbarItem.Identifier, canBeInsertedAt index: Int
    ) -> Bool {
        guard index != NSNotFound,
            let divider = toolbar.itemIdentifiers.firstIndex(of: .inspectorTrackingSeparator)
        else { return true }
        return index <= divider
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar isInserted: Bool
    ) -> NSToolbarItem? {
        let item = BrowserToolbarItem.named(identifier.rawValue, in: state)?.make(for: self, inPalette: !isInserted)
        if isInserted, let item { refresh(item) }
        return item
    }
}
