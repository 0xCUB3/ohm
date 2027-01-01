import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Moves a tab of a horizontal strip with the pointer, as Safari does: the tab itself follows, the others make room, and
/// the core hears where it went once it is let go. Pulled off the strip, it goes on as a drag that other windows, Split
/// View and the sidebar take.
@MainActor
@Observable
final class OrbitTabStripDrag: NSObject {
    // MARK: - Types

    /// A tab the pointer went down on, which a release selects and a move lifts.
    private struct Press {
        let tab: TabStateModel
        let origin: NSPoint
        /// What a release does, until the pointer has gone too far for a click.
        var click: (@MainActor () -> Void)?
    }

    /// What the strip on show gives a drag.
    struct Strip {
        let model: BrowserRootModel
        let windows: BrowserMacWindows?
        let closeHold: OrbitTabCloseHold
        let direction: LayoutDirection
        /// The strip before anything is lifted from it.
        let content: OrbitTabStripModel
        /// The pins on show. The others are in a menu.
        let pinIDs: [UUID]
        let geometry: OrbitTabStripGeometry
        /// Scrolls the tabs to an offset.
        let scrollTabs: @MainActor (CGFloat) -> Void
    }

    /// The strip's own place in its window, which stays as its tabs come and go.
    struct Anchor: NSViewRepresentable {
        let drag: OrbitTabStripDrag

        final class StripView: NSView {
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> NSView {
            let view = StripView()
            drag.attach(to: view)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) { drag.attach(to: view) }
    }

    // MARK: - Static Variables

    /// How far the pointer goes before a press is a drag.
    private static let threshold: CGFloat = 4
    /// How far off the strip a tab is pulled before it leaves it.
    private static let tearDistance: CGFloat = 22
    private static let escapeKey: UInt16 = 53

    // MARK: - Variables

    private(set) var lift: OrbitTabStripModel.Lift?
    /// Whether the lifted tab is drawn over the strip, under the pointer or on its way to its place.
    private(set) var isFloating = false
    /// Whether it has been let go and goes to its place.
    private(set) var isSettling = false
    /// Where the pointer holds it, from the strip's leading edge.
    private(set) var pointer: CGFloat = 0
    /// Where in the tab the pointer holds it, as a part of its length.
    @ObservationIgnored private(set) var fraction: CGFloat = 0.5
    /// How far the tabs are scrolled. Nothing is drawn again for it.
    @ObservationIgnored var scrollOffset: CGFloat = 0
    @ObservationIgnored private var strip: Strip?
    @ObservationIgnored private var press: Press?
    @ObservationIgnored private var home: OrbitTabStripPlace?
    /// The tab that left the strip in a drag of the system's.
    @ObservationIgnored private var departed: BrowserTabDragItem?
    /// Itself while that drag lasts, as the strip may go before it ends.
    @ObservationIgnored private var source: OrbitTabStripDrag?
    @ObservationIgnored private weak var view: NSView?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var scrolling: CADisplayLink?

    // MARK: - Initializers

    isolated deinit { stopTracking() }

    // MARK: - Actions - Strip

    func attach(to view: NSView) { self.view = view }

    /// Takes what the strip shows now. The strip calls it as it draws, so it changes nothing that is observed.
    func show(_ strip: Strip) { self.strip = strip }

    func isLifted(_ id: UUID) -> Bool { lift?.entry.id == id }

    /// Ends whatever is under way, with the tab where the core has it.
    func finish() {
        stopTracking()
        press = nil
        home = nil
        if isFloating { isFloating = false }
        if isSettling { isSettling = false }
        if lift != nil { lift = nil }
    }

    // MARK: - Actions - Pressing

    /// Follows a press on `tab`. Let go where it went down it is a click.
    func press(_ tab: TabStateModel, with event: NSEvent, click: @escaping @MainActor () -> Void) {
        finish()
        guard let origin = Self.screenLocation(of: event) else { return }
        press = Press(tab: tab, origin: origin, click: click)
        // The tab may change its place, and its view with it, while the mouse is down.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) {
            [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
    }

    /// - Returns: Whether nothing else should hear of the event.
    @discardableResult
    func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyDown {
            guard isFloating, event.keyCode == Self.escapeKey else { return false }
            lift?.place = home
            settle()
            return true
        }
        guard let location = Self.screenLocation(of: event) else { return false }
        if event.type == .leftMouseUp { release() } else { move(to: location, with: event) }
        return false
    }

    private func move(to location: NSPoint, with event: NSEvent) {
        guard let press, let view, let position = position(of: location) else { return }
        if !isFloating {
            guard hypot(location.x - press.origin.x, location.y - press.origin.y) >= Self.threshold else { return }
            self.press?.click = nil
            lift(press)
        }
        if position.y < -Self.tearDistance || position.y > view.bounds.height + Self.tearDistance {
            tearOff(press.tab, at: position, with: event)
        } else if isFloating {
            follow(position.x)
        }
    }

    private func lift(_ press: Press) {
        guard let strip, let origin = position(of: press.origin)?.x,
            let lift = strip.content.lifting(press.tab.id, canPin: canPin(press.tab)),
            let place = lift.place
        else { return }
        strip.closeHold.clear()
        let row = place.isPinned ? strip.geometry.pins : strip.geometry.tabs
        let index = place.isPinned ? strip.pinIDs.firstIndex(of: lift.entry.id) ?? place.index : place.index
        let start = row.start(of: index) - (place.isPinned ? 0 : scrollOffset)
        let length = row.lengths.indices.contains(index) ? row.lengths[index] : 0
        fraction = length > 0 ? max(0, min((origin - start) / length, 1)) : 0.5
        pointer = origin
        home = place
        self.lift = lift
        isFloating = true
        if let view {
            let scrolling = view.displayLink(target: self, selector: #selector(scrollPastEdge))
            scrolling.add(to: .main, forMode: .common)
            self.scrolling = scrolling
        }
    }

    private func release() {
        let click = press?.click
        press = nil
        stopTracking()
        guard isFloating else {
            click?()
            return
        }
        if let lift, lift.place != home, !commit(lift) { self.lift?.place = home }
        settle()
    }

    /// Lets the tab go to its place, where the strip's own takes over from it.
    private func settle() {
        press = nil
        stopTracking()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return finish() }
        let settled = lift?.entry.id
        withAnimation(OhmMotion.tabs) {
            isSettling = true
        } completion: { [weak self] in
            guard let self, isSettling, lift?.entry.id == settled else { return }
            finish()
        }
    }

    // MARK: - Actions - Following

    private func follow(_ position: CGFloat) {
        if pointer != position { pointer = position }
        takePlace()
    }

    /// Takes the place under the pointer. The strip asks again once it has made room, as its tabs' lengths follow from
    /// how many there are.
    func takePlace() {
        guard let strip, let lift, !isSettling, isFloating || lift.place != nil,
            let place = strip.geometry.place(
                at: pointer, holding: fraction, from: lift.place, scroll: scrollOffset),
            place != lift.place
        else { return }
        if let old = lift.place, old.isPinned != place.isPinned { OrbitHaptics.alignment() }
        self.lift?.place = place
    }

    @objc private func scrollPastEdge(_ link: CADisplayLink) {
        guard let strip, strip.geometry.tabsOverflow, isFloating, !isSettling, lift?.place?.isPinned == false
        else { return }
        let step = strip.geometry.scrollStep(at: pointer, holding: fraction)
        guard abs(step) > 0.1 else { return }
        strip.scrollTabs(scrollOffset + step)
        takePlace()
    }

    private func stopTracking() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        scrolling?.invalidate()
        scrolling = nil
    }

    // MARK: - Actions - Committing

    /// Whether the core would pin `tab` here. Of a tab from another Space it only knows whether there is room.
    private func canPin(_ tab: TabStateModel) -> Bool {
        guard let strip, !tab.isStartPage else { return false }
        let space = strip.content.space
        guard tab.placement != .pinned, space.shownTab(tab.id) != nil else {
            return strip.content.pins.count < TabPlacement.pinnedCapacity || tab.placement == .pinned
        }
        return strip.model.browser.canPlaceTabs(
            [tab.id], at: SidebarListGap(section: .pinned, folderID: nil, beforeRowID: nil),
            matching: BrowserSpaceRuntimeAssignment(space: space))
    }

    /// Has the core put `lift` where the strip shows it.
    private func commit(_ lift: OrbitTabStripModel.Lift) -> Bool {
        guard let strip, let first = lift.entry.tabs.first, let gap = strip.content.holding(lift).gap(for: lift)
        else { return false }
        let assignment = BrowserSpaceRuntimeAssignment(space: strip.content.space)
        let wasPinned = first.placement == .pinned
        guard strip.model.browser.placeTabs(lift.entry.tabs.map(\.id), at: gap, matching: assignment) else {
            return false
        }
        if wasPinned != (gap.section == .pinned) { strip.model.pages.select() }
        return true
    }

    // MARK: - Actions - Leaving

    /// Hands the tab to a drag of the system's, which every window, Split View and the sidebar hear.
    private func tearOff(_ tab: TabStateModel, at position: NSPoint, with event: NSEvent) {
        guard let strip, let view else { return }
        let space = strip.content.space
        let item = BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        guard let data = try? JSONEncoder().encode(item) else { return }
        let content = NSPasteboardItem()
        content.setData(data, forType: NSPasteboard.PasteboardType(UTType.json.identifier))
        let image = OrbitTabDragImage.render(tab, in: strip.model)
        let dragged = NSDraggingItem(pasteboardWriter: content)
        let location = view.convert(event.locationInWindow, from: nil)
        let held = strip.direction == .rightToLeft ? 1 - fraction : fraction
        dragged.setDraggingFrame(
            NSRect(
                x: location.x - held * image.size.width, y: location.y - image.size.height / 2,
                width: image.size.width, height: image.size.height),
            contents: image)
        let canPin = canPin(tab)
        finish()
        departed = item
        source = self
        lift = .init(entry: .init(id: tab.id, tabs: [tab]), canPin: canPin, place: nil)
        OrbitTabDragTracker.shared.beginDrag(item)
        let session = view.beginDraggingSession(with: [dragged], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    /// Ends the drag of a tab that left. Let go away from Ohm's windows it gets one of its own.
    fileprivate func returned(from point: NSPoint, taken: Bool) {
        OrbitTabDragTracker.shared.endDrag()
        let item = departed
        departed = nil
        defer {
            finish()
            source = nil
        }
        guard !taken, let item, let strip, NSEvent.pressedMouseButtons & 1 == 0,
            !NSApp.windows.contains(where: { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(point) }),
            let tab = strip.content.space.shownTab(item.tabID)
        else { return }
        OrbitTabWindowMove(
            tab: tab, space: strip.content.space,
            openTabs: OrbitTabActions.openTabs(in: strip.content.space, browser: strip.model.browser),
            browser: strip.model.browser, pages: strip.model.pages, windows: strip.windows)?.perform(at: point)
    }

    // MARK: - Actions - Arriving

    /// Makes room for a tab a drag holds over the strip, from this strip or another.
    /// - Returns: Whether it can be dropped there.
    func hover(_ item: BrowserTabDragItem) -> Bool {
        guard let strip, let view, let window = view.window,
            let position = position(of: window.convertPoint(toScreen: window.mouseLocationOutsideOfEventStream)),
            let tab = strip.model.browser.spaceModel(matching: item.spaceAssignment)?.shownTab(item.tabID),
            tab.placement.isPersons
        else { return false }
        if lift?.entry.tabs.map(\.id) != [tab.id] {
            finish()
            fraction = 0.5
            lift = .init(entry: .init(id: tab.id, tabs: [tab]), canPin: canPin(tab), place: nil)
        }
        pointer = position.x
        let place = strip.geometry.place(
            at: pointer, holding: fraction, from: lift?.place, scroll: scrollOffset)
        if lift?.place != place { lift?.place = place }
        return place != nil
    }

    /// Closes the room again as a drag leaves the strip.
    func unhover() {
        guard !isFloating, lift != nil else { return }
        if departed == nil { finish() } else { lift?.place = nil }
    }

    func drop(_ item: BrowserTabDragItem) -> Bool {
        defer {
            OrbitTabDragTracker.shared.endDrag()
            finish()
        }
        guard hover(item), let lift, let strip else { return false }
        let destination = BrowserSpaceRuntimeAssignment(space: strip.content.space)
        guard item.spaceAssignment != destination else {
            // Dropped back where it was, it has nothing to tell the core.
            _ = commit(lift)
            return true
        }
        guard let gap = strip.content.holding(lift).gap(for: lift) else { return false }
        return strip.model.browser.moveTab(
            item, to: gap.section, folderID: gap.folderID,
            before: gap.beforeRowID.flatMap { strip.content.firstTab(ofRow: $0) }, matching: destination)
    }

    // MARK: - Actions - Locations

    private static func screenLocation(of event: NSEvent) -> NSPoint? {
        event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }

    /// `screenLocation` from the strip's leading edge and its bottom.
    private func position(of screenLocation: NSPoint) -> NSPoint? {
        guard let strip, let view, let window = view.window else { return nil }
        let point = view.convert(window.convertPoint(fromScreen: screenLocation), from: nil)
        return NSPoint(x: strip.geometry.leading(of: point.x, in: strip.direction), y: point.y)
    }
}

// MARK: - Dragging Source

extension OrbitTabStripDrag: NSDraggingSource {
    func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(
        _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
    ) {
        returned(from: screenPoint, taken: !operation.isEmpty)
    }
}
