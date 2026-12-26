import AppKit
import OhmAgentRuntime
import SwiftUI
import Synchronization

/// An app a chat's agent uses, as its card shows it: the window it works in, and where in that window.
@MainActor
@Observable
final class OhmUsedApp: Identifiable {
    // MARK: - Types

    enum Phase { case working, resting }

    // MARK: - Static Variables

    /// How long after an action more is likely to follow, and its effect to show.
    private static let busy: Duration = .seconds(2)

    // MARK: - Variables

    let app: ComputerApp
    /// The chat, or the connection, whose agent uses it.
    let agentID: UUID
    /// Fixed at creation for sibling windows of the same app so `id` stays stable.
    let windowID: CGWindowID?
    fileprivate(set) var phase = Phase.working
    /// When the agent came to it, for the newest card to lead.
    fileprivate(set) var since = Date.now
    /// The window it works in, or nil while the app shows none.
    fileprivate(set) var window: OhmMacComputerWindow?
    fileprivate(set) var mark: OhmAgentMark? { didSet { lastAct = .now } }
    /// The window as it looks, or as it last looked.
    private(set) var picture: NSImage?
    @ObservationIgnored fileprivate var stop: (@MainActor () -> Void)?
    /// Has macOS itself say that the window is in use.
    @ObservationIgnored private lazy var share = OhmWindowShare { [weak self] in
        if let self { OhmUsedApps.shared.remove(self) }
    }
    @ObservationIgnored private var remoteStreamActive = false
    @ObservationIgnored private var lastAct = ContinuousClock.now

    nonisolated var id: String {
        if let windowID { return "\(app.bundleID):\(agentID.uuidString):\(windowID)" }
        return app.bundleID + agentID.uuidString
    }

    var icon: NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID).map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
    }

    // MARK: - Initializers

    fileprivate init(app: ComputerApp, agentID: UUID, windowID: CGWindowID? = nil) {
        self.app = app
        self.agentID = agentID
        self.windowID = windowID
    }

    // MARK: - Actions

    /// Brings the app itself forward, with the window Ask works in.
    func open() {
        guard let running else { return }
        running.unhide()
        if let window { OhmMacComputerScreen(running).raise(window) }
        running.activate(options: .activateAllWindows)
    }

    /// Pictures the window for as long as a card shows it: often while the agent acts, now and then while it thinks, and
    /// once after.
    func follow() async {
        guard let window, CGPreflightScreenCaptureAccess(), var pictures = try? await OhmWindowPictures(window) else {
            return
        }
        repeat {
            let began = ContinuousClock.now
            let image = try? await pictures.next()
            // An app the person no longer allows is seen no more.
            let answer = ComputerAppGrants.saved.entries.first { $0.app.bundleID == app.bundleID }?.answer
            guard !Task.isCancelled else { return }
            picture = answer == .never ? nil : image.map { NSImage(cgImage: $0, size: .zero) }
            let acts = lastAct + Self.busy > .now
            // A slow app has the agent to answer first.
            let pause = max(acts ? .milliseconds(250) : .milliseconds(1_200), (ContinuousClock.now - began) * 4)
            try? await Task.sleep(for: pause)
        } while phase == .working && !Task.isCancelled
    }

    /// The agent acts, in `window` when it says which.
    fileprivate func act(in window: OhmMacComputerWindow? = nil) {
        if let window, window != self.window { self.window = window }
        if !remoteStreamActive, let window = self.window, CGPreflightScreenCaptureAccess() { share.show(window) }
    }

    fileprivate func rest() {
        guard phase == .working else { return }
        share.end()
        (phase, mark, stop) = (.resting, nil, nil)
    }

    /// Temporarily suspends the 16×16 marker stream while remote Live Page streams this window directly.
    func setRemoteStreamActive(_ active: Bool) {
        remoteStreamActive = active
        if active {
            share.end()
        } else if phase == .working, let window, CGPreflightScreenCaptureAccess() {
            share.show(window)
        }
    }

    private var running: NSRunningApplication? {
        (window?.pid).flatMap(NSRunningApplication.init(processIdentifier:))
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first
    }
}

/// The apps agents use now, or used and left open. Nothing is kept or watched before one uses the first.
@MainActor
@Observable
final class OhmUsedApps {
    // MARK: - Types

    private struct WindowLease {
        let agentID: UUID
        let pid: pid_t?
        let bundleID: String?
    }

    // MARK: - Static Variables

    static let shared = OhmUsedApps()

    // MARK: - Variables

    private var apps: [OhmUsedApp] = []
    private var windowLeases: [CGWindowID: WindowLease] = [:]
    @ObservationIgnored private var pointers: [CGWindowID: OhmPointerPanel] = [:]

    // MARK: - Initializers

    private init() {
        // An app that quit has nothing to show.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self, let pid else { return }
                self.handleTerminated(pid: pid, bundleID: bundleID)
            }
        }
    }

    // MARK: - Actions

    /// The apps of the chat `agentID`, newest first.
    func apps(of agentID: UUID) -> [OhmUsedApp] {
        apps.filter { $0.agentID == agentID }.sorted { $0.since > $1.since }
    }

    /// The person allowed `app`, and the agent is about to act on it.
    /// Keeps sibling apps and windows active so multiple sharing pills stay live concurrently.
    func use(_ app: ComputerApp, by agentID: UUID, stop: @escaping @MainActor () -> Void) {
        let matching = apps.filter { $0.app == app && $0.agentID == agentID }
        if !matching.isEmpty {
            for used in matching {
                if used.phase == .resting { (used.phase, used.since) = (.working, .now) }
                used.stop = stop
                used.act()
            }
            return
        }
        let used = OhmUsedApp(app: app, agentID: agentID)
        apps.append(used)
        used.stop = stop
        used.act()
    }

    /// The app of `window` works in it now, spawning a per-window owner when a sibling window is already bound.
    func attend(to window: OhmMacComputerWindow?, by agentID: UUID? = nil) {
        guard let window else { return }
        let matched = used(in: window, by: agentID)
        if !matched.isEmpty {
            for used in matched { used.act(in: window) }
            return
        }
        let bundleID = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier
        guard let bundleID,
            let sibling = apps.first(where: {
                $0.phase == .working && $0.app.bundleID == bundleID && (agentID == nil || $0.agentID == agentID)
            })
        else { return }
        let owner = OhmUsedApp(app: sibling.app, agentID: sibling.agentID, windowID: window.id)
        owner.stop = sibling.stop
        apps.append(owner)
        owner.act(in: window)
    }

    /// The hand works at `frame`, a place on screen, in `window`.
    func show(_ gesture: ComputerGesture, at frame: CGRect, in window: OhmMacComputerWindow?, by agentID: UUID? = nil) {
        attend(to: window, by: agentID)
        guard let window,
            let mark = OhmAgentMark(
                gesture, at: frame.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY), in: window.bounds.size)
        else { return }
        for used in used(in: window, by: agentID) { used.mark = mark }
        let panel = pointers[window.id] ?? OhmPointerPanel()
        pointers[window.id] = panel
        panel.show(mark, over: window)
    }

    private func used(in window: OhmMacComputerWindow?, by agentID: UUID? = nil) -> [OhmUsedApp] {
        guard let window else { return [] }
        let working = apps.filter { $0.phase == .working && (agentID == nil || $0.agentID == agentID) }
        let byWindow = working.filter { $0.window?.id == window.id }
        if !byWindow.isEmpty { return byWindow }
        let bundleID = NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier
        return working.filter { $0.window == nil && $0.app.bundleID == bundleID }
    }

    /// The chat's task ended, or went on in a page.
    func rest(_ agentID: UUID) {
        release(by: agentID)
        for used in apps where used.agentID == agentID {
            if let windowID = used.window?.id { pointers.removeValue(forKey: windowID)?.close() }
            used.rest()
        }
    }

    /// Takes the card away, and the app from the agent that is using it.
    func remove(_ used: OhmUsedApp) {
        if let windowID = used.window?.id {
            release(by: used.agentID, windowID: windowID)
            pointers.removeValue(forKey: windowID)?.close()
        }
        used.stop?()
        used.rest()
        apps.removeAll { $0 === used }
    }

    private func handleTerminated(pid: pid_t, bundleID: String?) {
        let hasLiveSibling =
            bundleID.map { id in
                NSWorkspace.shared.runningApplications.contains {
                    $0.bundleIdentifier == id && $0.processIdentifier != pid && !$0.isTerminated
                }
            } ?? false
        let removedApps = apps.filter { used in
            if let windowPID = used.window?.pid { return windowPID == pid }
            return !hasLiveSibling && bundleID != nil && used.app.bundleID == bundleID
        }
        for used in removedApps {
            if let windowID = used.window?.id { pointers.removeValue(forKey: windowID)?.close() }
            used.rest()
        }
        let removedIDs = Set(removedApps.map(\.id))
        apps.removeAll { removedIDs.contains($0.id) }
        windowLeases = windowLeases.filter { windowID, lease in
            let matchesPID = lease.pid == pid
            let matchesUnboundBundle =
                lease.pid == nil && !hasLiveSibling && bundleID != nil && lease.bundleID == bundleID
            if matchesPID || matchesUnboundBundle {
                pointers.removeValue(forKey: windowID)?.close()
                return false
            }
            return true
        }
        OhmWindowPictures.removeQueue(for: pid)
        OhmMacComputer.shared.removeResources(for: pid)
    }

    // MARK: - Actions - Window Leases

    /// Whether `windowID` is currently claimed by an active agent other than `excluding`.
    func inUse(_ windowID: CGWindowID, excluding agentID: UUID? = nil) -> Bool {
        guard let lease = windowLeases[windowID] else { return false }
        return agentID.map { lease.agentID != $0 } ?? true
    }

    /// Claims exclusive control of `windowID` for `agentID`, failing if another agent holds it.
    @discardableResult
    func claim(windowID: CGWindowID, by agentID: UUID, bundleID: String? = nil, pid: pid_t? = nil) -> Bool {
        if let existing = windowLeases[windowID], existing.agentID != agentID {
            return false
        }
        let resolvedBundleID =
            bundleID ?? windowLeases[windowID]?.bundleID
            ?? apps.first { $0.agentID == agentID && $0.window?.id == windowID }?.app.bundleID
        let resolvedPID =
            pid ?? windowLeases[windowID]?.pid
            ?? apps.first { $0.agentID == agentID && $0.window?.id == windowID }?.window?.pid
        windowLeases[windowID] = WindowLease(agentID: agentID, pid: resolvedPID, bundleID: resolvedBundleID)
        return true
    }

    /// Releases leases held by `agentID`, or only `windowID` when specified.
    func release(by agentID: UUID, windowID: CGWindowID? = nil) {
        if let windowID {
            if windowLeases[windowID]?.agentID == agentID {
                windowLeases.removeValue(forKey: windowID)
            }
            return
        }
        windowLeases = windowLeases.filter { $0.value.agentID != agentID }
    }
}

/// The agent's pointer over the window it works in, where the person can see that window and only for as long as the
/// pointer shows. It takes no clicks and no keys.
@MainActor
final class OhmPointerPanel {
    // MARK: - Types

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    // MARK: - Static Variables

    /// The windows pointers are drawn in now, for whoever asks what covers a place.
    nonisolated static let numbers = Mutex<Set<Int>>([])

    // MARK: - Variables

    private var panel: NSPanel?
    private var content: NSHostingView<OhmAgentPointerView>?
    private var leaving: Task<Void, Never>?
    private var activeWindowNumber: Int?

    // MARK: - Actions

    func show(_ mark: OhmAgentMark, over window: OhmMacComputerWindow) {
        let place = CGPoint(
            x: window.bounds.minX + mark.place.x * window.bounds.width,
            y: window.bounds.minY + mark.place.y * window.bounds.height)
        // macOS would put it over what covers the window, when that is Ohm's own.
        guard window.isInSight(at: place) else { return close() }
        let panel = panel ?? open(mark)
        content?.rootView = OhmAgentPointerView(mark: mark)
        // The window server measures from the top of the first screen, AppKit from its bottom.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let frame = NSRect(
            x: window.bounds.minX, y: top - window.bounds.maxY, width: window.bounds.width,
            height: window.bounds.height)
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        if !panel.isVisible { panel.order(.above, relativeTo: Int(window.id)) }
        if let previous = activeWindowNumber, previous != panel.windowNumber {
            Self.numbers.withLock { _ = $0.remove(previous) }
        }
        activeWindowNumber = panel.windowNumber
        Self.numbers.withLock { _ = $0.insert(panel.windowNumber) }
        leaving?.cancel()
        leaving = Task { [weak self] in
            guard (try? await Task.sleep(for: OhmAgentPointerView.patience + .seconds(0.4))) != nil else { return }
            self?.close()
        }
    }

    private func open(_ mark: OhmAgentMark) -> NSPanel {
        let panel = Panel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.setAccessibilityElement(false)
        let content = NSHostingView(rootView: OhmAgentPointerView(mark: mark))
        panel.contentView = content
        (self.panel, self.content) = (panel, content)
        return panel
    }

    func close() {
        leaving?.cancel()
        panel?.close()
        if let number = activeWindowNumber {
            Self.numbers.withLock { _ = $0.remove(number) }
        }
        (panel, content, leaving, activeWindowNumber) = (nil, nil, nil, nil)
    }
}
