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
    @ObservationIgnored private var lastAct = ContinuousClock.now

    nonisolated var id: String { app.bundleID + agentID.uuidString }

    var icon: NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID).map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
    }

    // MARK: - Initializers

    fileprivate init(app: ComputerApp, agentID: UUID) {
        self.app = app
        self.agentID = agentID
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
        if let window = self.window, CGPreflightScreenCaptureAccess() { share.show(window) }
    }

    fileprivate func rest() {
        guard phase == .working else { return }
        share.end()
        (phase, mark, stop) = (.resting, nil, nil)
    }

    /// Temporarily suspends the 16×16 marker stream while remote Live Page streams this window directly.
    func setRemoteStreamActive(_ active: Bool) {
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
        let bundleID: String?
    }

    // MARK: - Static Variables

    static let shared = OhmUsedApps()

    // MARK: - Variables

    private var apps: [OhmUsedApp] = []
    private var windowLeases: [CGWindowID: WindowLease] = [:]
    @ObservationIgnored private let pointer = OhmPointerPanel()

    // MARK: - Initializers

    private init() {
        // An app that quit has nothing to show.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            MainActor.assumeIsolated {
                self?.apps.removeAll { $0.app.bundleID == bundleID }
                if let bundleID {
                    self?.windowLeases = self?.windowLeases.filter { $0.value.bundleID != bundleID } ?? [:]
                }
            }
        }
    }

    // MARK: - Actions

    /// The apps of the chat `agentID`, newest first.
    func apps(of agentID: UUID) -> [OhmUsedApp] {
        apps.filter { $0.agentID == agentID }.sorted { $0.since > $1.since }
    }

    /// The person allowed `app`, and the agent is about to act on it.
    func use(_ app: ComputerApp, by agentID: UUID, stop: @escaping @MainActor () -> Void) {
        let used = apps.first { $0.app == app && $0.agentID == agentID } ?? OhmUsedApp(app: app, agentID: agentID)
        if !apps.contains(where: { $0 === used }) { apps.append(used) }
        for other in apps where other.agentID == agentID && other !== used { other.rest() }
        if used.phase == .resting { (used.phase, used.since) = (.working, .now) }
        used.stop = stop
        used.act()
    }

    /// The app of `window` works in it now.
    func attend(to window: OhmMacComputerWindow?) {
        for used in used(in: window) { used.act(in: window) }
    }

    /// The hand works at `frame`, a place on screen, in `window`.
    func show(_ gesture: ComputerGesture, at frame: CGRect, in window: OhmMacComputerWindow?) {
        attend(to: window)
        guard let window,
            let mark = OhmAgentMark(
                gesture, at: frame.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY), in: window.bounds.size)
        else { return }
        for used in used(in: window) { used.mark = mark }
        pointer.show(mark, over: window)
    }

    private func used(in window: OhmMacComputerWindow?) -> [OhmUsedApp] {
        let bundleID = window.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier }
        return apps.filter { $0.phase == .working && $0.app.bundleID == bundleID }
    }

    /// The chat's task ended, or went on in a page.
    func rest(_ agentID: UUID) {
        release(by: agentID)
        for used in apps where used.agentID == agentID { used.rest() }
    }

    /// Takes the card away, and the app from the agent that is using it.
    func remove(_ used: OhmUsedApp) {
        if let windowID = used.window?.id {
            release(by: used.agentID, windowID: windowID)
        }
        used.stop?()
        used.rest()
        apps.removeAll { $0 === used }
    }

    // MARK: - Actions - Window Leases

    /// Whether `windowID` is currently claimed by an active agent other than `excluding`.
    func inUse(_ windowID: CGWindowID, excluding agentID: UUID? = nil) -> Bool {
        guard let lease = windowLeases[windowID] else { return false }
        return agentID.map { lease.agentID != $0 } ?? true
    }

    /// Claims exclusive control of `windowID` for `agentID`, failing if another agent holds it.
    @discardableResult
    func claim(windowID: CGWindowID, by agentID: UUID, bundleID: String? = nil) -> Bool {
        if let existing = windowLeases[windowID], existing.agentID != agentID {
            return false
        }
        let resolvedBundleID =
            bundleID ?? windowLeases[windowID]?.bundleID
            ?? apps.first { $0.agentID == agentID && $0.window?.id == windowID }?.app.bundleID
        windowLeases[windowID] = WindowLease(agentID: agentID, bundleID: resolvedBundleID)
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
    // MARK: - Static Variables

    /// The window it is drawn in now, for whoever asks what covers a place.
    nonisolated static let number = Mutex<Int?>(nil)

    // MARK: - Variables

    private var panel: NSPanel?
    private var content: NSHostingView<OhmAgentPointerView>?
    private var leaving: Task<Void, Never>?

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
        panel.order(.above, relativeTo: Int(window.id))
        Self.number.withLock { $0 = panel.windowNumber }
        leaving?.cancel()
        leaving = Task { [weak self] in
            guard (try? await Task.sleep(for: OhmAgentPointerView.patience + .seconds(0.4))) != nil else { return }
            self?.close()
        }
    }

    private func open(_ mark: OhmAgentMark) -> NSPanel {
        let panel = NSPanel(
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

    private func close() {
        leaving?.cancel()
        panel?.close()
        (panel, content, leaving) = (nil, nil, nil)
        Self.number.withLock { $0 = nil }
    }
}
