import AppKit
import OSLog
import Observation
import OhmAgentRuntime
import OhmDeviceLink
@preconcurrency import ScreenCaptureKit
import Synchronization

/// Keeps what is private out of a shared display, from its picture and from its input, while the sharing goes on.
///
/// Refused apps and Ohm itself are left out whole. Ohm's ordinary windows are let back in one by one, so one that just
/// opened stays hidden until it is known to be ordinary. A picture goes out only if every window on screen has been
/// looked at, so an app that opens while the display is shared never shows before it is known to be harmless.
@MainActor
final class OhmDesktopShield: OhmPictureGuard {
    // MARK: - Types

    /// Whether pictures may go out, which any thread may ask.
    private struct Clearance {
        /// The windows a picture may be sent with on screen, or nil while none may be sent.
        var windows: Set<CGWindowID>?
        /// Goes up whenever that ends, so a picture taken before never passes for one taken after.
        var epoch: UInt64 = 0
        /// Ohm's own windows whose standing is being followed.
        var followed: Set<CGWindowID>?
    }

    /// A window the filter shows or hides although it shouldn't.
    private struct Mistake: Hashable {
        let window: CGWindowID
        let isShown: Bool
    }

    /// What a capture filter leaves out, by the rule ScreenCaptureKit has for it.
    struct Coverage: Equatable {
        var hiddenApps: Set<pid_t> = []
        /// Windows shown although their app is hidden, or hidden although it isn't.
        var exceptions: Set<CGWindowID> = []
        var bounds = CGRect.zero

        func hides(_ window: OhmMacComputerWindow) -> Bool {
            hiddenApps.contains(window.pid) != exceptions.contains(window.id)
        }
    }

    /// What this Mac says about its display, and how the filter for it is changed.
    @MainActor
    struct Desktop {
        /// Everything on screen, front to back.
        var windows: @Sendable () -> [OhmMacComputerWindow] = {
            OhmMacComputerWindow.listed(.optionOnScreenOnly, kCGNullWindowID)
        }
        var windowAt: (CGPoint) -> OhmMacComputerWindow? = { OhmMacComputerWindow.hit(at: $0) }
        /// The processes typing may go to. A panel can take it without its app coming to the front.
        var typingTargets: () -> [pid_t] = {
            [OhmMacComputerSPI.frontApp?.processIdentifier, OhmDesktopShield.focusedApp()].compactMap(\.self)
        }
        var keyWindow: () -> CGWindowID? = { NSApp.keyWindow.flatMap { CGWindowID(exactly: $0.windowNumber) } }
        var bounds: () -> CGRect
        var isRefused: (pid_t, String?) -> Bool = { pid, owner in
            let app = NSRunningApplication(processIdentifier: pid)
            return BrowserComputerAppProtection(bundleID: app?.bundleIdentifier, appName: app?.localizedName ?? owner)
                == .refused
        }
        /// Whether a window of Ohm's own is an ordinary one.
        var showsOhmWindow: (OhmMacComputerWindow) -> Bool
    }

    // MARK: - Static Variables

    /// Marks a panel of Ohm's that never shows on a shared display, although the window it is attached to does.
    static let hiddenPanel = NSUserInterfaceItemIdentifier("ohm.hidden-from-sharing")
    private static let logger = Logger(subsystem: "app.ohm.browser", category: "DesktopShield")
    private static let interval: Duration = .milliseconds(200)
    private static let windowServer = "Window Server"

    // MARK: - Variables

    private let desktop: Desktop
    private nonisolated let listWindows: @Sendable () -> [OhmMacComputerWindow]
    private(set) var applied = Coverage()
    /// What the filter still got wrong after the last update, which another one wouldn't change.
    private var unfixable: Set<Mistake> = []
    /// Whether something showed that must not, so only pictures a new filter made may go out.
    private var needsFreshPicture = false
    private let clearance = Mutex(Clearance())
    private let wake = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private var tasks: [Task<Void, Never>] = []
    private var isUpdating = false

    // MARK: - Initializers

    init(desktop: Desktop) { (self.desktop, listWindows) = (desktop, desktop.windows) }

    convenience init(display: CGDirectDisplayID, showsOhmWindow: @escaping (OhmMacComputerWindow) -> Bool) {
        self.init(desktop: Desktop(bounds: { CGDisplayBounds(display) }, showsOhmWindow: showsOhmWindow))
    }

    // MARK: - Actions - Picture

    /// A filter for `display` that leaves out what must not show now.
    func filter(for display: CGDirectDisplayID) async throws -> (filter: SCContentFilter, coverage: Coverage) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let shared = content.displays.first(where: { $0.displayID == display }) else {
            throw ScreenShareAvailability.targetUnavailable
        }
        let hiddenApps = content.applications.filter {
            $0.processID == getpid() || desktop.isRefused($0.processID, $0.applicationName)
        }
        var coverage = Coverage(hiddenApps: Set(hiddenApps.map(\.processID)), bounds: desktop.bounds())
        coverage.exceptions = Set(desktop.windows().filter { coverage.hides($0) == shows($0) }.map(\.id))
        let exceptions = content.windows.filter { coverage.exceptions.contains($0.windowID) }
        coverage.exceptions = Set(exceptions.map(\.windowID))
        return (
            SCContentFilter(display: shared, excludingApplications: hiddenApps, exceptingWindows: exceptions), coverage
        )
    }

    /// Whether the filter has to be set again even if it stays the same, to be rid of the pictures from before.
    var discardsPictures: Bool { needsFreshPicture }

    /// Watches the display from now on. `update` changes the capture's filter and answers what the new one covers.
    func start(
        covering coverage: Coverage, update: @escaping @MainActor () async throws -> Coverage,
        retryPicture: @escaping @MainActor () -> Void
    ) {
        applied = coverage
        inspect(update: update, retryPicture: retryPicture)
        tasks = [
            Task { [weak self, wakes = wake.stream] in
                for await _ in wakes { self?.inspect(update: update, retryPicture: retryPicture) }
            },
            Task { [wake = wake.continuation] in
                while (try? await Task.sleep(for: Self.interval)) != nil { wake.yield() }
            },
        ]
    }

    func stop() {
        close()
        for task in tasks { task.cancel() }
        tasks = []
        wake.continuation.finish()
    }

    /// Lets a picture just taken be encoded, or answers nil. One taken with a window on screen that nobody looked at
    /// yet has that done first.
    nonisolated func admit() -> UInt64? {
        let onScreen = listWindows().map(\.id)
        let epoch = clearance.withLock { $0.windows?.isSuperset(of: onScreen) == true ? $0.epoch : nil }
        if epoch == nil { wake.continuation.yield() }
        return epoch
    }

    /// Runs `send` for a picture let through at `epoch`, unless something became private since. That can't happen while
    /// it runs, so once a window is private nothing taken before leaves this Mac.
    nonisolated func send(admittedAt epoch: UInt64, _ send: () -> Bool) -> Bool {
        clearance.withLock { $0.windows != nil && $0.epoch == epoch && send() }
    }

    /// Lets no picture out, those being encoded included, until the display was looked at again.
    private nonisolated func close() {
        clearance.withLock { clearance in
            guard clearance.windows != nil else { return }
            clearance.windows = nil
            clearance.epoch += 1
        }
    }

    /// Classifies `windows`, and closes at once when what an Ohm window of theirs shows changes, before it does.
    private func shown(of windows: [OhmMacComputerWindow]) -> Set<CGWindowID> {
        let own = Set(windows.filter { $0.pid == getpid() }.map(\.id))
        let follows = clearance.withLock { clearance in
            defer { clearance.followed = own }
            return clearance.followed != own
        }
        func classify() -> Set<CGWindowID> { Set(windows.filter(shows).map(\.id)) }
        guard follows else { return classify() }
        return withObservationTracking(classify) { [weak self] in
            guard let self else { return }
            clearance.withLock { $0.followed = nil }
            close()
            wake.continuation.yield()
        }
    }

    /// Looks at what is on screen, and has the filter follow it. Right after an update, `attempted` is what it was for.
    private func inspect(
        update: @escaping @MainActor () async throws -> Coverage, retryPicture: @escaping @MainActor () -> Void,
        after attempted: Set<Mistake>? = nil
    ) {
        let windows = desktop.windows()
        let shown = shown(of: windows)
        let mistakes = Set(
            windows.filter { applied.hides($0) == shown.contains($0.id) }
                .map { Mistake(window: $0.id, isShown: !applied.hides($0)) })
        let isLeaking = mistakes.contains(where: \.isShown)
        if isLeaking { needsFreshPicture = true }
        // While the filter changes, what it hides isn't known. Something that turned private just then waits for it.
        let isWaiting = isUpdating && clearance.withLock { $0.windows == nil }
        if needsFreshPicture {
            close()
        } else if !isWaiting {
            let known = Set(windows.map(\.id))
            let isNews = clearance.withLock { clearance in
                defer { clearance.windows = known }
                return clearance.windows != known
            }
            if isNews { retryPicture() }
        }
        // A window no filter can hide holds the picture back until it is gone. One that came meanwhile gets its own.
        if let attempted { unfixable = mistakes.intersection(attempted) }
        guard !isUpdating,
            needsFreshPicture && !isLeaking || !mistakes.isSubset(of: unfixable) || applied.bounds != desktop.bounds()
        else { return }
        isUpdating = true
        let discards = needsFreshPicture
        Task { [weak self] in
            do {
                let coverage = try await update()
                guard let self else { return }
                (applied, isUpdating) = (coverage, false)
                // Every picture from before is gone then, whatever showed meanwhile. A harmless change discards none.
                if discards { needsFreshPicture = false }
                inspect(update: update, retryPicture: retryPicture, after: mistakes)
            } catch {
                self?.isUpdating = false
                Self.logger.error("Couldn’t update the display’s filter: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Actions - Input

    /// Why input may not go to `destination`, or nil when it may.
    func rejection(of destination: OhmTakeoverInput.Destination) -> TakeoverInputRejection? {
        switch destination {
        case .pointer(let point):
            guard desktop.bounds().contains(point), let window = desktop.windowAt(point) else { return .invalidTarget }
            // The menu bar is the window server's, and what opens from it belongs to the app in front.
            if window.owner == Self.windowServer { return rejection(of: .keyboard) }
            return shows(window) ? nil : .protectedTarget
        case .keyboard:
            let targets = desktop.typingTargets()
            guard !targets.isEmpty else { return .invalidTarget }
            for pid in targets where pid != getpid() {
                if desktop.isRefused(pid, nil) { return .protectedTarget }
            }
            guard targets.contains(getpid()) else { return nil }
            let key = desktop.keyWindow()
            return desktop.windows().contains { $0.id == key && shows($0) } ? nil : .protectedTarget
        }
    }

    // MARK: - Actions - Classification

    private func shows(_ window: OhmMacComputerWindow) -> Bool {
        window.pid == getpid() ? desktop.showsOhmWindow(window) : !desktop.isRefused(window.pid, window.owner)
    }

    /// The process that has the keyboard, when macOS says.
    static func focusedApp() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var value: CFTypeRef?
        var pid: pid_t = 0
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID(),
            AXUIElementGetPid(value as! AXUIElement, &pid) == .success
        else { return nil }
        return pid
    }
}
