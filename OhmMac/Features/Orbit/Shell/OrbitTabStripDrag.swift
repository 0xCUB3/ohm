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

    /// A tab the pointer went down on, which a move lifts.
    private struct Press {
        let tab: TabStateModel
        let previousTabID: UUID?
        let origin: NSPoint
        weak var window: NSWindow?
        /// What a release does, until the pointer has gone too far for a click.
        var click: (@MainActor () -> Void)?
    }

    /// What the strip on show gives a drag.
    struct Strip {
        let model: BrowserRootModel
        let windows: BrowserMacWindows?
        /// Moves a tab here from another window.
        let coordinator: BrowserMacWindowCoordinator?
        let closeHold: OrbitTabCloseHold
        let direction: LayoutDirection
        /// The strip before anything is lifted from it.
        let content: OrbitTabStripModel
        let isCompactFallback: Bool
        var metrics: OrbitTabStripMetrics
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
    /// How often a tab takes another place as the strip makes room for it, before it keeps the one it has.
    private static let maximumSteps = 4
    /// How many frames in a row the button is up before its release counts as missed. The system knows of a release a
    /// moment before the app hears of it, and the first frame alone would cancel a drag that is just being dropped.
    private static let releaseFrames = 3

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
    /// Whether the main button is down now, whatever the app has heard.
    @ObservationIgnored var isButtonDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    @ObservationIgnored private var framesReleased = 0
    /// How far the tabs are scrolled. Nothing is drawn again for it.
    @ObservationIgnored var scrollOffset: CGFloat = 0
    @ObservationIgnored private var strip: Strip?
    @ObservationIgnored private var press: Press?
    /// The tab that left the strip in a drag of the system's.
    @ObservationIgnored private var departed: BrowserTabDragItem?
    /// Itself while that drag lasts, as the strip may go before it ends.
    @ObservationIgnored private var source: OrbitTabStripDrag?
    @ObservationIgnored private weak var view: NSView?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var scrolling: CADisplayLink?

    /// Whether it still hears the pointer.
    var isTracking: Bool { monitor != nil || scrolling != nil }
    /// The lifted tab's own place, or nil for one that isn't the strip's.
    private var home: OrbitTabStripPlace? {
        guard let lift, let tab = lift.entry.tabs.first,
            let own = strip?.content.lifting(tab.id, canPin: lift.canPin), own.entry.id == lift.entry.id
        else { return nil }
        return own.place
    }
    /// Whether the strip still has what is lifted from it, in a Space the window shows unlocked.
    private var isCurrent: Bool {
        guard let strip, let lift else { return false }
        let space = strip.content.space
        return strip.model.browser.shownSpace?.id == space.id && !strip.model.spaceAccess.isLocked(space)
            && lift.entry.tabs.allSatisfy { space.shownTab($0.id) != nil }
    }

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
        if isFloating { isFloating = false }
        if isSettling { isSettling = false }
        if lift != nil { lift = nil }
    }

    /// Gives up a tab under the pointer that closed meanwhile.
    func endIfGone() {
        if isFloating, !isCurrent { finish() }
    }

    /// Gives up a drag that nobody finishes, and the tab goes back.
    @objc func cancel() {
        guard isFloating, !isSettling else {
            if press != nil { finish() }
            return
        }
        guard isCurrent, let home else { return finish() }
        lift?.place = home
        settle()
    }

    // MARK: - Actions - Pressing

    /// Only a click that began on the open pill can edit its address on release.
    func press(_ tab: TabStateModel, with event: NSEvent, click: @escaping @MainActor () -> Void) {
        finish()
        guard let strip, strip.model.browser.shownSpace?.id == strip.content.space.id,
            !strip.model.selectedSpaceIsLocked
        else { return }
        let origin = Self.screenLocation(of: event)
        // Compact replaces the entire strip when entering or leaving a split. Keep the drag source until release.
        let changesStrip = tab.splitGroupID == nil ? strip.isCompactFallback : strip.metrics.isCompact
        let selectedID = strip.model.browser.shownTab?.id
        let selects = !changesStrip && selectedID != tab.id && OrbitTabPress.selectsOnPress(event)
        press = Press(
            tab: tab, previousTabID: selects ? selectedID : nil, origin: origin, window: event.window,
            click: selects ? nil : click)
        // The tab may change its place, and its view with it, while the mouse is down.
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp, .leftMouseDown, .mouseMoved, .keyDown]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
        }
        let center = NotificationCenter.default
        // In Full Screen the toolbar is in a window of its own, which is never key.
        for window in [event.window, strip.windows?.window(for: strip.model.windowID)].compactMap({ $0 }) {
            center.addObserver(
                self, selector: #selector(cancel), name: NSWindow.didResignKeyNotification, object: window)
        }
        center.addObserver(
            self, selector: #selector(cancel), name: NSApplication.didResignActiveNotification, object: nil)
        if selects { click() }
    }

    /// - Returns: Whether nothing else should hear of the event.
    @discardableResult
    func handle(_ event: NSEvent) -> Bool {
        guard let press else { return false }
        if event.type == .keyDown {
            guard isFloating, event.keyCode == Self.escapeKey else { return false }
            cancel()
            return true
        }
        let isOwn = event.window === press.window
        if event.type == .leftMouseDragged {
            if isOwn { move(to: Self.screenLocation(of: event), with: event) }
        } else if event.type == .leftMouseUp, isOwn {
            move(to: Self.screenLocation(of: event), with: nil)
            release()
        } else {
            // The mouse is up, or down anew, and the release went unheard.
            cancel()
        }
        return false
    }

    /// - Parameter event: The event to take the tab off the strip with, or nil where it has been let go.
    private func move(to location: NSPoint, with event: NSEvent?) {
        guard let press, let view, let position = position(of: location) else { return }
        if !isFloating {
            guard hypot(location.x - press.origin.x, location.y - press.origin.y) >= Self.threshold else { return }
            self.press?.click = nil
            lift(press)
        }
        guard !isFloating || isCurrent else { return finish() }
        if position.y < -Self.tearDistance || position.y > view.bounds.height + Self.tearDistance {
            if let event { return tearOff(press, with: event) }
            let home = home
            lift?.place = home
        } else if isFloating {
            pointer = position.x
            takePlace()
        }
    }

    private func lift(_ press: Press) {
        guard let strip, let origin = position(of: press.origin)?.x,
            let lift = strip.content.lifting(press.tab.id, canPin: canPin(press.tab)),
            let place = lift.place
        else { return }
        let layout = strip.metrics.layout(of: strip.content, holding: nil)
        let row = place.isPinned ? layout.geometry.pins : layout.geometry.tabs
        let index =
            place.isPinned ? layout.pins.firstIndex { $0.id == lift.entry.id } ?? place.index : place.index
        let start = row.start(of: index) - (place.isPinned ? 0 : scrollOffset)
        let length = row.lengths.indices.contains(index) ? row.lengths[index] : 0
        fraction = length > 0 ? max(0, min((origin - start) / length, 1)) : 0.5
        pointer = origin
        strip.closeHold.clear()
        self.strip?.metrics.heldCount = nil
        self.lift = lift
        isFloating = true
        framesReleased = 0
        if let view {
            let scrolling = view.displayLink(target: self, selector: #selector(followFrame))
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
        guard isCurrent else { return finish() }
        let home = home
        if let lift, lift.place != home, gap(for: lift).map({ commit(lift, into: $0) }) != true {
            self.lift?.place = home
        }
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

    /// Takes the place under the pointer. Making room changes the other tabs' lengths, so it asks again for each place
    /// it takes until it keeps one, rather than when the strip is next drawn.
    func takePlace() {
        guard let strip, var lift, !isSettling, isFloating || lift.place != nil else { return }
        let before = lift.place
        place(&lift, in: strip, home: isFloating ? home : nil)
        guard lift.place != before else { return }
        if let before, let place = lift.place, before.isPinned != place.isPinned { OrbitHaptics.alignment() }
        self.lift = lift
    }

    private func place(_ lift: inout OrbitTabStripModel.Lift, in strip: Strip, home: OrbitTabStripPlace?) {
        for _ in 0..<Self.maximumSteps {
            let place = strip.metrics.layout(of: strip.content, holding: lift).geometry.place(
                at: pointer, holding: fraction, from: lift.place, home: home, scroll: scrollOffset)
            guard place != lift.place else { return }
            lift.place = place
        }
    }

    /// Scrolls the tabs while the dragged one reaches past them, and gives the drag up once its release was missed.
    @objc func followFrame() {
        guard let strip, let lift, isFloating, !isSettling else { return stopTracking() }
        guard isButtonDown() else {
            framesReleased += 1
            if framesReleased >= Self.releaseFrames { cancel() }
            return
        }
        framesReleased = 0
        guard lift.place?.isPinned == false else { return }
        let geometry = strip.metrics.layout(of: strip.content, holding: lift).geometry
        guard geometry.tabsOverflow else { return }
        let step = geometry.scrollStep(at: pointer, holding: fraction)
        guard abs(step) > 0.1 else { return }
        strip.scrollTabs(scrollOffset + step)
        takePlace()
    }

    private func stopTracking() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        scrolling?.invalidate()
        scrolling = nil
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Actions - Committing

    /// Whether the core would pin `tab` here. A tab the Space doesn't have yet needs room among its own pins, even one
    /// that is pinned where it comes from.
    private func canPin(_ tab: TabStateModel) -> Bool {
        guard let strip, !tab.isStartPage else { return false }
        let space = strip.content.space
        guard let own = space.shownTab(tab.id) else {
            return space.pinSource === space && space.shownPins.count < TabPlacement.pinnedCapacity
        }
        if own.placement == .pinned { return true }
        return strip.model.browser.canPlaceTabs(
            [tab.id], at: SidebarListGap(section: .pinned, folderID: nil, beforeRowID: nil),
            matching: BrowserSpaceRuntimeAssignment(space: space))
    }

    /// Where the core puts `lift` for it to lie where the strip shows it, or nil once that place is gone. The strip may
    /// not have been drawn since the core changed, so it asks the Space as it is now.
    private func gap(for lift: OrbitTabStripModel.Lift) -> SidebarListGap? {
        guard let strip,
            let now = OrbitTabStripModel.make(in: strip.model, ask: nil, cache: OrbitTabStripCache()),
            now.space.id == strip.content.space.id, let carried = strip.content.carrying(lift, into: now)
        else { return nil }
        return now.holding(carried).gap(for: carried)
    }

    /// Has the core put `lift` into `gap`.
    private func commit(_ lift: OrbitTabStripModel.Lift, into gap: SidebarListGap) -> Bool {
        guard let strip, let first = lift.entry.tabs.first else { return false }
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
    private func tearOff(_ press: Press, with event: NSEvent) {
        guard let strip, let view else { return }
        let tab = press.tab
        let space = strip.content.space
        let item = BrowserTabDragItem(
            tabID: tab.id, spaceID: space.id, profileID: space.profileID, windowID: strip.model.windowID)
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
        OrbitTabDragTracker.shared.beginDrag(item, restoring: press.previousTabID, in: strip.model)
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
        guard let strip, !strip.model.spaceAccess.isLocked(strip.content.space), let view, let window = view.window,
            let position = position(of: window.convertPoint(toScreen: window.mouseLocationOutsideOfEventStream)),
            let tab = tab(of: item, in: strip), tab.placement.isPersons
        else { return false }
        var held = OrbitTabStripModel.Lift(
            entry: .init(id: tab.id, tabs: [tab]), canPin: canPin(tab), place: nil)
        if let lift, lift.entry.tabs.map(\.id) == [tab.id] {
            // The pins may have filled since.
            held.place = held.canPin || lift.place?.isPinned != true ? lift.place : nil
        } else {
            finish()
            fraction = 0.5
        }
        pointer = position.x
        place(&held, in: strip, home: nil)
        if lift == nil || lift?.place != held.place { lift = held }
        return held.place != nil
    }

    /// The tab of `item`, which a window with a workspace of its own may have in the Space this one shows.
    private func tab(of item: BrowserTabDragItem, in strip: Strip) -> TabStateModel? {
        if let space = strip.model.browser.spaceModel(matching: item.spaceAssignment),
            let tab = space.shownTab(item.tabID)
        {
            return tab
        }
        guard item.spaceAssignment == BrowserSpaceRuntimeAssignment(space: strip.content.space) else { return nil }
        return item.windowID.flatMap { strip.coordinator?.existingModel(for: $0) }?
            .browser.spaceModel(matching: item.spaceAssignment)?.shownTab(item.tabID)
    }

    /// Closes the room again as a drag leaves the strip.
    func unhover() {
        guard !isFloating, lift != nil else { return }
        if departed == nil { finish() } else { lift?.place = nil }
    }

    /// - Returns: Whether the core took the tab.
    func drop(_ item: BrowserTabDragItem) -> Bool {
        defer {
            OrbitTabDragTracker.shared.endDrag()
            finish()
        }
        guard hover(item), let lift, let strip else { return false }
        let space = BrowserSpaceRuntimeAssignment(space: strip.content.space)
        // Dropped where it is, it has nothing to tell the core of its place.
        let keepsPlace = item.spaceAssignment == space && lift.place == home
        let gap = keepsPlace ? nil : gap(for: lift)
        guard keepsPlace || gap != nil else { return false }
        if let gap, item.spaceAssignment != space { return strip.model.browser.moveTab(item, into: space, at: gap) }
        if let source = item.windowID, source != strip.model.windowID {
            return transfer(item, as: lift, into: gap, from: source, in: strip)
        }
        return gap.map { commit(lift, into: $0) } ?? true
    }

    /// Takes a tab from another window that shows the same Space and puts it into `gap`, or leaves its place alone.
    /// What can be refused is asked before the tab leaves the other window.
    private func transfer(
        _ item: BrowserTabDragItem, as lift: OrbitTabStripModel.Lift, into gap: SidebarListGap?, from source: UUID,
        in strip: Strip
    ) -> Bool {
        let space = strip.content.space
        // Of a tab this workspace doesn't have yet the core can't be asked. `hover` knows whether the pins have room,
        // and `gap` is between what the Space lists now.
        if let gap, space.shownTab(item.tabID) != nil,
            !strip.model.browser.canPlaceTabs(
                [item.tabID], at: gap, matching: BrowserSpaceRuntimeAssignment(space: space))
        {
            return false
        }
        guard strip.coordinator?.move(item, from: source, to: strip.model.windowID) == true else { return false }
        return gap.map { commit(lift, into: $0) } ?? true
    }

    // MARK: - Actions - Locations

    private static func screenLocation(of event: NSEvent) -> NSPoint {
        event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }

    /// `screenLocation` from the strip's leading edge and its bottom.
    private func position(of screenLocation: NSPoint) -> NSPoint? {
        guard let strip, let view, let window = view.window else { return nil }
        let point = view.convert(window.convertPoint(fromScreen: screenLocation), from: nil)
        return NSPoint(x: strip.metrics.leading(of: point.x, in: strip.direction), y: point.y)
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
