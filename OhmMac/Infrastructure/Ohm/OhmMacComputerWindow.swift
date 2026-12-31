import AppKit
import ApplicationServices
import OhmAgentRuntime
@preconcurrency import ScreenCaptureKit
import Synchronization

/// A window as the window server lists it. Shared by computer use and live remote previews.
struct OhmMacComputerWindow: Equatable {
    // MARK: - Types

    /// An element on the way up from one to its window, and the window the server draws it in.
    struct Ancestor {
        let role: String?
        let id: CGWindowID?

        init(role: String?, id: CGWindowID?) { (self.role, self.id) = (role, id) }

        init(_ element: AXUIElement) {
            self.init(
                role: OhmMacComputer.string(element, kAXRoleAttribute), id: OhmMacComputerSPI.windowID(of: element))
        }
    }

    // MARK: - Variables

    let id: CGWindowID
    let pid: pid_t
    let layer: Int
    let bounds: CGRect
    let title: String?
    let isOnScreen: Bool
    /// The name of the process it belongs to, which not every process that has windows is an app to give.
    var owner: String? = nil

    var boundsNow: CGRect { Self.listed(.optionIncludingWindow, id).first?.bounds ?? bounds }
    var isAlive: Bool {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first else {
            return false
        }
        let owner = info[kCGWindowOwnerPID as String] as? pid_t
        let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
        return owner == pid && alpha > 0
    }
    var isPointer: Bool { OhmPointerPanel.numbers.withLock { $0.contains(Int(id)) } }

    // MARK: - Actions

    func isInSight(at point: CGPoint, among windows: [OhmMacComputerWindow] = onScreen()) -> Bool {
        windows.first { $0.layer == 0 && $0.bounds.contains(point) && !$0.isPointer }?.id == id
    }

    /// Converts a window-local top-left point into the coordinate system `NSEvent.mouseEvent(...).cgEvent` expects.
    /// macOS flips `cgEvent` Y against primary screen height, not window height.
    static func eventLocation(for topLeft: CGPoint, primaryScreenHeight: CGFloat? = nil) -> CGPoint {
        let screenH = primaryScreenHeight ?? NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: topLeft.x, y: screenH - topLeft.y)
    }

    /// The window a click at `point`, measured from the top left of the main display, would reach.
    @MainActor
    static func hit(at point: CGPoint) -> OhmMacComputerWindow? {
        let number = NSWindow.windowNumber(at: eventLocation(for: point), belowWindowWithWindowNumber: 0)
        return CGWindowID(exactly: number).flatMap { listed(.optionIncludingWindow, $0).first }
    }

    /// The window of app `pid` that has its keyboard, or nil when Accessibility doesn't say. A popover can have it while
    /// the window it is over counts as the focused one.
    static func focused(of pid: pid_t) -> OhmMacComputerWindow? {
        let app = accessibleApp(pid)
        let element =
            OhmMacComputer.element(app, kAXFocusedUIElementAttribute)
            ?? OhmMacComputer.element(app, kAXFocusedWindowAttribute)
        return element.flatMap(OhmMacComputerSPI.windowID).flatMap { listed(.optionIncludingWindow, $0).first }
    }

    /// Whether it is a sheet or popover of `window`'s, by what Accessibility says it hangs from. Where it lies says
    /// nothing, since another window of the app can lie there too.
    func isAttached(to window: OhmMacComputerWindow) -> Bool {
        guard pid == window.pid else { return false }
        let app = Self.accessibleApp(pid)
        var ancestry: [Ancestor] = []
        var element = OhmMacComputer.element(app, kAXFocusedUIElementAttribute)
        while let current = element, ancestry.count < 64 {
            ancestry.append(Ancestor(current))
            element = OhmMacComputer.element(current, kAXParentAttribute)
        }
        if Self.hangs(id, from: window.id, by: ancestry) { return true }
        // One without the focus is still among what its window holds.
        return OhmMacComputer.elements(app, kAXWindowsAttribute)
            .first { OhmMacComputerSPI.windowID(of: $0) == window.id }
            .map { OhmMacComputer.elements($0, kAXChildrenAttribute) }?
            .contains {
                Self.hangs(id, from: window.id, by: [Ancestor($0), Ancestor(role: kAXWindowRole, id: window.id)])
            }
            == true
    }

    /// Whether the chain from an element up to its window goes through `id` and ends at `window`.
    static func hangs(_ id: CGWindowID, from window: CGWindowID, by ancestry: [Ancestor]) -> Bool {
        guard let top = ancestry.firstIndex(where: { $0.role == kAXWindowRole }), ancestry[top].id == window else {
            return false
        }
        return ancestry[..<top].contains { $0.id == id }
    }

    /// Makes it the main window of the app in front. macOS doesn't let an app in the background bring up another by
    /// asking for it, but does as Accessibility.
    @MainActor
    func bringForward() {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.activate()
        _ = OhmMacComputer.set(Self.accessibleApp(pid), kAXFrontmostAttribute, kCFBooleanTrue)
        OhmMacComputer.shared.raise(self, of: app)
        if let element = OhmMacComputer.shared.axWindowElement(for: id, pid: pid) {
            _ = OhmMacComputer.set(element, kAXMainAttribute, kCFBooleanTrue)
        }
    }

    private static func accessibleApp(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return app
    }

    static func onScreen() -> [OhmMacComputerWindow] {
        listed([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    }

    static func windows(of pid: pid_t) -> [OhmMacComputerWindow] {
        all(of: pid).filter { $0.isOnScreen || $0.title?.isEmpty == false }
    }

    static func all(of pid: pid_t? = nil) -> [OhmMacComputerWindow] {
        var onScreen: [OhmMacComputerWindow] = []
        var offScreen: [OhmMacComputerWindow] = []
        for window in listed([.optionAll, .excludeDesktopElements], kCGNullWindowID)
        where (pid == nil || (window.pid == pid && window.layer == 0))
            && window.bounds.width > 40 && window.bounds.height > 40
        {
            if window.isOnScreen { onScreen.append(window) } else { offScreen.append(window) }
        }
        return onScreen + offScreen
    }

    static func listed(_ option: CGWindowListOption, _ window: CGWindowID) -> [OhmMacComputerWindow] {
        (CGWindowListCopyWindowInfo(option, window) as? [[String: Any]] ?? []).compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let box = info[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: box),
                (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            return OhmMacComputerWindow(
                id: id, pid: pid, layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds,
                title: info[kCGWindowName as String] as? String,
                isOnScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false,
                owner: info[kCGWindowOwnerName as String] as? String)
        }
    }
}

/// Pictures of one window of another app, never of anything over it, with known secret fields covered.
struct OhmWindowPictures {
    // MARK: - Types

    enum Failure: LocalizedError {
        case windowGone
        case boundsChanged
        case secretFrameUnknown
        case captureFailed(String)

        var errorDescription: String? {
            switch self {
            case .windowGone: "That window is gone."
            case .boundsChanged: "The window moved or resized while capturing it."
            case .secretFrameUnknown: "A secret field in that window reported no bounds, so no picture was taken."
            case .captureFailed(let reason): "Could not capture the window: \(reason)."
            }
        }
    }

    // MARK: - Static Variables

    private static let cardSide: CGFloat = 420
    private static let filterLifetime: Duration = .seconds(4)
    private static let queues = Mutex<[pid_t: DispatchQueue]>([:])
    private static let filterCache = Mutex<
        [CGWindowID: (pid: pid_t, filter: SCContentFilter, at: ContinuousClock.Instant)]
    >([:])

    static func queue(for pid: pid_t) -> DispatchQueue {
        queues.withLock { map in
            if let existing = map[pid] { return existing }
            let created = DispatchQueue(label: "app.ohm.window-pictures.\(pid)", qos: .utility)
            map[pid] = created
            return created
        }
    }

    static func removeQueue(for pid: pid_t) {
        queues.withLock { _ = $0.removeValue(forKey: pid) }
        filterCache.withLock { cache in
            cache = cache.filter { $0.value.pid != pid }
        }
    }

    static func invalidateFilter(for windowID: CGWindowID) {
        filterCache.withLock { _ = $0.removeValue(forKey: windowID) }
    }

    // MARK: - Variables

    private let window: OhmMacComputerWindow
    private let side: CGFloat
    private let bounds: CGRect
    private let filter: SCContentFilter
    private let configuration: SCStreamConfiguration

    // MARK: - Initializers

    init(_ window: OhmMacComputerWindow, side: CGFloat = cardSide) async throws {
        self.window = window
        self.side = side
        bounds = window.boundsNow
        filter = try await Self.filter(of: window)
        configuration = Self.makeConfiguration(filter: filter, side: side)
    }

    // MARK: - Actions

    private static func makeConfiguration(filter: SCContentFilter, side: CGFloat) -> SCStreamConfiguration {
        let size = filter.contentRect.size
        let scale = min(CGFloat(filter.pointPixelScale), side / max(size.width, size.height, 1))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(size.width * scale))
        configuration.height = max(1, Int(size.height * scale))
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.shouldBeOpaque = true
        return configuration
    }

    private static func captureImage(
        windowID: CGWindowID, filter: SCContentFilter, configuration: SCStreamConfiguration
    ) async throws -> CGImage {
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            invalidateFilter(for: windowID)
            if let fallback = OhmMacComputerSPI.captureWindow(windowID) { return fallback }
            throw Failure.captureFailed(error.localizedDescription)
        }
    }

    static func filter(of window: OhmMacComputerWindow, useCache: Bool = true) async throws -> SCContentFilter {
        if useCache,
            let cached = filterCache.withLock({ $0[window.id] }),
            cached.pid == window.pid,
            ContinuousClock.now - cached.at < filterLifetime
        {
            return cached.filter
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard
            let shared = content.windows.first(where: {
                $0.windowID == window.id && $0.owningApplication?.processID == window.pid
            })
        else { throw Failure.windowGone }
        let built = SCContentFilter(desktopIndependentWindow: shared)
        filterCache.withLock { $0[window.id] = (window.pid, built, .now) }
        return built
    }

    mutating func next() async throws -> CGImage? {
        if bounds != window.boundsNow {
            Self.invalidateFilter(for: window.id)
            self = try await Self(window, side: side)
        }
        return try await picture(of: nil)?.image
    }

    /// Captures the window (or `region` in screen points) with secret fields masked, reporting the real reason on failure.
    func picture(of region: CGRect?) async throws -> (image: CGImage, scale: CGFloat)? {
        try await captureWithReason(of: region)
    }

    /// Captures the window reusing pre-scanned normalized secret frames when supplied and only re-scanning
    /// after capture if `didChange()` reports an AX notification during capture.
    func captureWithReason(
        of region: CGRect? = nil,
        preScannedSecrets: [CGRect]? = nil,
        hasPreScan: Bool = false,
        didChange: (@Sendable () -> Bool)? = nil
    ) async throws -> (image: CGImage, scale: CGFloat) {
        guard bounds == window.boundsNow else { throw Failure.boundsChanged }
        let before: [CGRect]?
        if hasPreScan {
            before = preScannedSecrets
        } else {
            before = await Self.scanSecrets(in: window, bounds: bounds)
        }
        guard let before else { throw Failure.secretFrameUnknown }
        let whole = try await Self.captureImage(windowID: window.id, filter: filter, configuration: configuration)
        guard bounds == window.boundsNow else { throw Failure.boundsChanged }
        let after: [CGRect]?
        if hasPreScan, let didChange, !didChange() {
            after = []
        } else {
            after = await Self.scanSecrets(in: window, bounds: bounds)
        }
        guard let after else { throw Failure.secretFrameUnknown }
        return try Self.redactAndCrop(whole, bounds: bounds, secrets: before + after, region: region)
    }

    /// Captures the window image (no secret masking yet) so callers can run it in parallel with `walkTree`.
    static func captureRaw(_ window: OhmMacComputerWindow, side: CGFloat = cardSide) async throws -> (
        image: CGImage, bounds: CGRect
    ) {
        let bounds = window.boundsNow
        let filter = try await Self.filter(of: window)
        let configuration = Self.makeConfiguration(filter: filter, side: side)
        guard bounds == window.boundsNow else { throw Failure.boundsChanged }
        let whole = try await Self.captureImage(windowID: window.id, filter: filter, configuration: configuration)
        guard bounds == window.boundsNow else { throw Failure.boundsChanged }
        return (whole, bounds)
    }

    /// Applies fail-closed secret redaction and optional region cropping to a captured window image.
    static func redactAndCrop(
        _ whole: CGImage,
        bounds: CGRect,
        secrets: [CGRect],
        region: CGRect?
    ) throws -> (image: CGImage, scale: CGFloat) {
        guard let image = Self.cover(secrets, on: whole) else { throw Failure.secretFrameUnknown }
        let scale = CGFloat(image.width) / max(bounds.width, 1)
        guard let region else { return (image, scale) }
        let part = region.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        let pixels = CGRect(
            x: part.minX * scale, y: part.minY * scale, width: part.width * scale, height: part.height * scale)
        guard let cropped = image.cropping(to: pixels.integral) else {
            throw Failure.captureFailed("region outside window")
        }
        return (cropped, scale)
    }

    static func scanSecrets(in window: OhmMacComputerWindow, bounds: CGRect) async -> [CGRect]? {
        guard AXIsProcessTrusted() else { return nil }
        return await withCheckedContinuation { continuation in
            Self.queue(for: window.pid).async {
                guard let axWindow = OhmMacComputer.shared.axWindowElement(for: window.id, pid: window.pid) else {
                    // Window exposes no AX element at all; callers already block password managers and system prompts.
                    return continuation.resume(returning: [])
                }
                guard bounds.width > 0, bounds.height > 0 else {
                    return continuation.resume(returning: [])
                }
                let frames = ComputerSecrets.secretFrames(
                    in: axWindow,
                    read: { OhmMacComputer.secretElement(for: $0) },
                    readValue: { OhmMacComputer.string($0, kAXValueAttribute) })
                continuation.resume(
                    returning: frames?.map { frame in
                        CGRect(
                            x: (frame.minX - bounds.minX) / bounds.width,
                            y: (frame.minY - bounds.minY) / bounds.height,
                            width: frame.width / bounds.width,
                            height: frame.height / bounds.height)
                    })
            }
        }
    }

    private static func cover(_ places: [CGRect], on image: CGImage) -> CGImage? {
        guard !places.isEmpty else { return image }
        let (width, height) = (CGFloat(image.width), CGFloat(image.height))
        guard
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(NSColor.gray.cgColor)
        for place in places {
            context.fill(
                CGRect(
                    x: place.minX * width, y: (1 - place.maxY) * height, width: place.width * width,
                    height: place.height * height))
        }
        return context.makeImage()
    }
}
