import AppKit
import Observation

/// Normal windows present the app's workspace. Temporary windows own disposable
/// workspaces and borrow the source Space's website profile.
@Observable
@MainActor
final class BrowserMacWindowCoordinator {
    static let windowSentToBackNotification = Notification.Name("OhmBrowserMacWindowSentToBack")

    let browser: BrowserStore
    private let pages: BrowserPagePool
    private let privatePages: BrowserPagePool?
    let spaceAccess: BrowserSpaceAccessController
    let windowLayouts: BrowserWindowLayouts
    /// Where every window's utility lists keep the person's choices.
    private let utilityDefaults: UserDefaults?
    @ObservationIgnored private var windows: [UUID: BrowserMacWindowModel] = [:]
    /// Front-to-back order of browser windows (including the private window) maintained in-process from AppKit focus
    /// notifications so hot callers never trigger synchronous `NSApp.orderedWindows` WindowServer IPC.
    @ObservationIgnored private var windowOrder: [UUID] = []
    @ObservationIgnored private nonisolated(unsafe) var focusObservers: [NSObjectProtocol] = []
    /// Temporary windows that closed or whose transfer was canceled. They are
    /// never restored, so a scene that asks for one again once it went, as
    /// SwiftUI does while it tears a window down, gets nothing instead of a
    /// new workspace.
    @ObservationIgnored private var retiredTemporaryWindows: Set<UUID> = []

    init(
        browser: BrowserStore, pages: BrowserPagePool, privatePages: BrowserPagePool? = nil,
        spaceAccess: BrowserSpaceAccessController, windowLayouts: BrowserWindowLayouts, utilityDefaults: UserDefaults?
    ) {
        self.browser = browser
        self.pages = pages
        self.privatePages = privatePages
        self.spaceAccess = spaceAccess
        self.windowLayouts = windowLayouts
        self.utilityDefaults = utilityDefaults
        let center = NotificationCenter.default
        let focusNames: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification]
        focusObservers =
            focusNames.map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                    guard let window = notification.object as? NSWindow else { return }
                    MainActor.assumeIsolated {
                        self?.noteWindowFocused(window)
                    }
                }
            } + [
                center.addObserver(forName: Self.windowSentToBackNotification, object: nil, queue: .main) {
                    [weak self] notification in
                    guard let window = notification.object as? NSWindow else { return }
                    MainActor.assumeIsolated {
                        self?.noteWindowSentToBack(window)
                    }
                }
            ]
    }

    deinit {
        let observers = focusObservers
        if !observers.isEmpty {
            DispatchQueue.main.async {
                for observer in observers { NotificationCenter.default.removeObserver(observer) }
            }
        }
    }

    func existingModel(for id: UUID) -> BrowserMacWindowModel? { windows[id] }

    /// The page pool of each open window.
    var openWindowPages: [BrowserPagePool] { windows.values.map(\.pages) }

    /// Managed window IDs ordered frontmost first without querying WindowServer.
    var orderedWindowIDs: [UUID] {
        guard windows.count > 1 else { return Array(windows.keys) }
        var seen = Set<UUID>()
        var ordered: [UUID] = []
        ordered.reserveCapacity(windows.count)
        for id in windowOrder where windows[id] != nil && seen.insert(id).inserted {
            ordered.append(id)
        }
        for id in windows.keys where seen.insert(id).inserted {
            ordered.append(id)
        }
        return ordered
    }

    /// All presented browser window IDs (including the private window when presented), ordered frontmost first.
    var stackedPresentedWindowIDs: [UUID] {
        var presented: [UUID] = []
        var presentedSet = Set<UUID>()
        if let privatePages, privatePages.presentationWindow != nil {
            presented.append(privatePages.windowID)
            presentedSet.insert(privatePages.windowID)
        }
        for model in windows.values where model.pages.presentationWindow != nil {
            presented.append(model.id)
            presentedSet.insert(model.id)
        }
        var seen = Set<UUID>()
        var ordered: [UUID] = []
        ordered.reserveCapacity(presented.count)
        if let keyWindow = NSApp.keyWindow, let keyID = trackedWindowID(for: keyWindow),
            presentedSet.contains(keyID), seen.insert(keyID).inserted
        {
            ordered.append(keyID)
        }
        for id in windowOrder where presentedSet.contains(id) && seen.insert(id).inserted {
            ordered.append(id)
        }
        for id in presented where seen.insert(id).inserted {
            ordered.append(id)
        }
        return ordered
    }

    /// The same, with the window in front first.
    var orderedWindowPages: [BrowserPagePool] {
        orderedWindowIDs.compactMap { windows[$0]?.pages }
    }

    private func trackedWindowID(for window: NSWindow) -> UUID? {
        if let privatePages, privatePages.presentationWindow === window { return privatePages.windowID }
        return windows.first(where: { $0.value.window === window })?.key
    }

    private func bringToFront(_ id: UUID) {
        windowOrder.removeAll { $0 == id }
        windowOrder.insert(id, at: 0)
    }

    private func appendIfAbsent(_ id: UUID) {
        if !windowOrder.contains(id) { windowOrder.append(id) }
    }

    private func noteWindowFocused(_ window: NSWindow) {
        guard let id = trackedWindowID(for: window) else { return }
        bringToFront(id)
    }

    private func noteWindowSentToBack(_ window: NSWindow) {
        guard let id = trackedWindowID(for: window) else { return }
        windowOrder.removeAll { $0 == id }
        windowOrder.append(id)
    }

    func notePrivateWindowAttached(_ window: NSWindow) {
        guard let privatePages else { return }
        if window.isKeyWindow || window.isMainWindow {
            bringToFront(privatePages.windowID)
        } else {
            appendIfAbsent(privatePages.windowID)
        }
    }

    func notePrivateWindowClosed() {
        guard let privatePages else { return }
        windowOrder.removeAll { $0 == privatePages.windowID }
    }

    func preparePresentation(_ window: NSWindow, for id: UUID) {
        guard let model = windows[id] else { return }
        model.window = window
    }

    func model(for request: BrowserMacWindowRequest) -> BrowserMacWindowModel? {
        guard !retiredTemporaryWindows.contains(request.id) else { return nil }
        if let existing = windows[request.id] { return existing }
        let source = request.sourceWindowID.flatMap { windows[$0]?.browser } ?? browser
        let windowBrowser: BrowserStore
        let state: BrowserWindowStateStore
        if request.kind == .temporary {
            guard let assignment = request.sourceAssignment,
                let temporary = browser.makeTemporaryWindowStore(in: assignment, id: request.id)
            else { return nil }
            windowBrowser = temporary
            state = BrowserWindowStateStore(
                id: request.id, browser: temporary, layouts: BrowserWindowLayouts(defaults: nil))
        } else {
            // A window without a record of its own starts as the window it was
            // opened from shows.
            windowBrowser = browser.makeWindowStore(
                BrowserWindowOpening(id: request.id, saved: true, copying: source.windowID))
            state = BrowserWindowStateStore(id: request.id, browser: windowBrowser, layouts: windowLayouts)
        }
        let transient = BrowserTransientBrowsingCoordinator()
        let windowPages = pages.makeWindowPool(
            browser: windowBrowser, sharesRuntimes: request.kind == .normal,
            transientBrowsing: transient, spaceAccess: spaceAccess)
        let model = BrowserMacWindowModel(
            request: request, browser: windowBrowser, pages: windowPages,
            transientBrowsing: transient, windowState: state, utilityDefaults: utilityDefaults)
        windows[request.id] = model
        return model
    }

    @discardableResult
    func attach(_ window: NSWindow, to id: UUID) -> Bool {
        guard let model = windows[id] else {
            window.close()
            return false
        }
        model.window = window
        model.pages.bindNativeWindow(window)
        model.browser.closesWithLastTab = { [weak window] in window?.performClose(nil) }
        if window.isKeyWindow || window.isMainWindow {
            bringToFront(id)
        } else {
            appendIfAbsent(id)
        }
        return windows[id] === model
    }

    func closeWindow(_ id: UUID) {
        windowOrder.removeAll { $0 == id }
        guard let model = windows.removeValue(forKey: id) else { return }
        if model.isTemporary {
            model.pages.closeWindowWorkspace()
            model.windowState.removePersistedState()
            model.browser.family.temporarySettingsBrowser?.close()
        } else {
            model.pages.releaseWindowPresentation()
        }
        model.browser.close()
        // A temporary window's workspace is its own and goes with it.
        if model.isTemporary {
            retiredTemporaryWindows.insert(id)
            model.browser.family.close()
        }
    }

    /// Closes each temporary window whose workspace the core closed, because
    /// the Space it borrowed was deleted, took another profile or lost its
    /// owner.
    func reconcileTemporaryWorkspaces() {
        let invalid = windows.values.filter {
            $0.isTemporary && !$0.browser.family.isOpen
        }
        for model in invalid {
            model.pages.closeWindowWorkspace()
            model.window?.close()
            closeWindow(model.id)
        }
    }

    @discardableResult
    func move(_ item: BrowserTabDragItem, from sourceID: UUID, to destinationID: UUID) -> Bool {
        guard sourceID != destinationID, let source = windows[sourceID], let destination = windows[destinationID]
        else { return false }
        return transfer(item, from: source, to: destination)
    }

    func windowID(at screenPoint: CGPoint, excluding sourceID: UUID) -> UUID? {
        guard
            let window = NSApp.orderedWindows.first(where: {
                $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(screenPoint)
            })
        else {
            return nil
        }
        return windows.values.first(where: { $0.window === window && $0.id != sourceID })?.id
    }

    func isInsideWindow(_ id: UUID, screenPoint: CGPoint) -> Bool {
        windows[id]?.window?.frame.contains(screenPoint) == true
    }

    /// The core decides whether the dragged tab may leave its window: the
    /// window still shows the Space with its profile and it is unlocked, holds
    /// the tab, and the drag carries that tab alone. A Space this window is
    /// deleting never lets a tab go.
    private func canTearOff(_ item: BrowserTabDragItem, from model: BrowserMacWindowModel) -> Bool {
        guard model.browser.spaceModel(matching: item.spaceAssignment) != nil else { return false }
        let question = CanTearOff(
            windowID: model.browser.windowID, spaceID: item.spaceID, profileID: item.profileID,
            tabID: item.tabID, draggedTabs: nil)
        return (try? model.browser.core.query(question))?.allowed == true
    }

    /// Moves the tab and its live page to `destination`'s window.
    private func transfer(
        _ item: BrowserTabDragItem, from source: BrowserMacWindowModel, to destination: BrowserMacWindowModel
    ) -> Bool {
        guard canTearOff(item, from: source),
            let targetSpace = destination.browser.spaceModel(matching: item.spaceAssignment),
            !spaceAccess.isLocked(targetSpace),
            source.browser.canTransferTab(
                item.tabID, matching: item.spaceAssignment,
                to: destination.browser, in: item.spaceAssignment)
        else { return false }
        let images = source.browser.core.state.favicons
        guard
            let tab = source.browser.spaceModel(matching: item.spaceAssignment)?.shownTab(item.tabID)
                .map({ BrowserPageTab($0, images: images) }),
            destination.pages.canTransferTabRuntime(
                from: source.pages, matching: item.runtimeAssignment, in: targetSpace)
        else { return false }
        guard
            source.browser.transferTab(
                item.tabID, matching: item.spaceAssignment, to: destination.browser, in: item.spaceAssignment)
        else { return false }
        // Both moves have been validated above. There is no actor suspension
        // between committing the workspace graphs and relocating the runtime.
        let movedTab =
            destination.browser.spaceModel(matching: item.spaceAssignment)?.shownTab(tab.id)
            .map { BrowserPageTab($0, images: destination.browser.core.state.favicons) } ?? tab
        let transferred = destination.pages.transferTabRuntime(
            from: source.pages, matching: item.runtimeAssignment, as: movedTab, in: targetSpace)
        assert(transferred)
        source.pages.reconcile()
        source.pages.select()
        destination.pages.reconcile()
        destination.pages.select()
        destination.pages.setWindowFocused(true)
        destination.window?.makeKeyAndOrderFront(nil)
        bringToFront(destination.id)
        return true
    }
}
