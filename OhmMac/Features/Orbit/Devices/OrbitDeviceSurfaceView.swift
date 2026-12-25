import AppKit
import CoreGraphics
import OhmAgentRuntime
import SwiftUI

#if canImport(IOSurface)
    import IOSurface
#endif

/// Single-window NSView bridge presenting a booted device's framebuffer with zero-copy `IOSurface`
/// binding on Apple Simulators and an adaptive `CGImage` fallback elsewhere (such as Android emulators).
struct OrbitDeviceSurfaceView: NSViewRepresentable {
    let controller: OhmDeviceController
    let device: OhmDeviceInfo
    var isActive: Bool = true
    var isInteractive: Bool = true
    var onInputFeedback: ((OhmDeviceActionResult) -> Void)?
    var onContentSizeChange: ((CGSize) -> Void)?
    func makeNSView(context: Context) -> OrbitDeviceSurfaceHostView { OrbitDeviceSurfaceHostView(frame: .zero) }
    func updateNSView(_ view: OrbitDeviceSurfaceHostView, context: Context) {
        view.configure(
            controller: controller, device: device, isActive: isActive, isInteractive: isInteractive,
            onInputFeedback: onInputFeedback, onContentSizeChange: onContentSizeChange)
    }
    static func dismantleNSView(_ view: OrbitDeviceSurfaceHostView, coordinator: ()) { view.tearDown() }
}

/// Backing `NSView` owning the zero-copy `CALayer` surface, adaptive pacing timer, visibility observers,
/// and direct pointer/keyboard input routing. Holds zero timers, tasks, or `IOSurface` handles when idle.
@MainActor
final class OrbitDeviceSurfaceHostView: NSView {
    // MARK: - Static Variables

    private static let activeIntervalNs: UInt64 = 16_666_667
    private static let changingIntervalNs: UInt64 = 33_333_333
    private static let idleIntervalNs: UInt64 = 1_000_000_000
    private static let fallbackActiveIntervalNs: UInt64 = 150_000_000
    private static let fallbackIdleIntervalNs: UInt64 = 1_500_000_000
    private static let longPressThresholdMs = 450
    private static let interactionBoost: Duration = .milliseconds(1200)
    private static let frameChangeHold: Duration = .milliseconds(500)
    private static let logicalSpecialKeys: [UInt16: String] = [
        36: "return", 48: "tab", 49: "space", 51: "delete", 53: "escape", 76: "enter",
        117: "forwarddelete", 123: "left", 124: "right", 125: "down", 126: "up",
    ]

    // MARK: - Variables

    private let surfaceLayer = CALayer()
    private var controller: OhmDeviceController?
    private var device: OhmDeviceInfo?
    private var isActive = false
    private var isInteractive = true
    private var onInputFeedback: ((OhmDeviceActionResult) -> Void)?
    private var onContentSizeChange: ((CGSize) -> Void)?
    #if canImport(IOSurface)
        private var currentSurface: IOSurfaceRef?
    #endif
    private var lastSurfaceSeed: UInt32 = 0
    private var lastFrameHash: UInt64 = 0
    private var lastContentSize: CGSize = .zero
    private var lastReportedContentSize: CGSize = .zero
    private var lastInteractionAt, lastFrameChangeAt: ContinuousClock.Instant?
    private var surfaceTimer: DispatchSourceTimer?
    private var fallbackTask: Task<Void, Never>?
    private var captureGeneration: UInt64 = 0
    private var occlusionObserver: NSObjectProtocol?
    private var didActObserver: NSObjectProtocol?
    private var dragStart: (point: NSPoint, time: ContinuousClock.Instant)?
    private var scrollAccum: (anchor: CGPoint, dx: CGFloat, dy: CGFloat)?
    private var scrollFlushTask: Task<Void, Never>?
    private var currentIntervalNs: UInt64 = 0
    override var acceptsFirstResponder: Bool { isInteractive }
    private var shouldRender: Bool {
        isActive && device?.isBooted == true && controller != nil && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
    }
    private var targetIntervalNs: UInt64 {
        let now = ContinuousClock.now
        if let t = lastInteractionAt, t.duration(to: now) < Self.interactionBoost { return Self.activeIntervalNs }
        if let t = lastFrameChangeAt, t.duration(to: now) < Self.frameChangeHold { return Self.changingIntervalNs }
        return Self.idleIntervalNs
    }
    private var deviceContentRect: CGRect {
        let s =
            lastContentSize.width > 0 && lastContentSize.height > 0 ? lastContentSize : (device?.screenSize ?? .zero)
        guard s.width > 0, s.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let k = min(bounds.width / s.width, bounds.height / s.height)
        return CGRect(
            x: bounds.midX - s.width * k / 2, y: bounds.midY - s.height * k / 2,
            width: s.width * k, height: s.height * k)
    }

    // MARK: - Initializers

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        surfaceLayer.contentsGravity = .resizeAspect
        surfaceLayer.backgroundColor = NSColor.clear.cgColor
        surfaceLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(surfaceLayer)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    isolated deinit { tearDown() }

    // MARK: - Actions - Lifecycle & Visibility

    override func hitTest(_ point: NSPoint) -> NSView? {
        isInteractive ? super.hitTest(point) : nil
    }
    override func layout() {
        super.layout()
        surfaceLayer.frame = bounds
    }
    override func viewDidHide() {
        super.viewDidHide()
        stopRendering(releaseSurface: true)
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateRenderLoop()
    }
    override func mouseDragged(with event: NSEvent) { noteInteraction() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        detachObservers()
        if newWindow == nil { stopRendering(releaseSurface: true) }
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detachObservers()
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.updateRenderLoop() } }
            didActObserver = NotificationCenter.default.addObserver(
                forName: OhmDeviceController.didActNotification, object: nil, queue: .main
            ) { [weak self] note in
                let actedID = note.object as? String
                MainActor.assumeIsolated {
                    guard let self, self.shouldRender, actedID == self.device?.id else { return }
                    self.noteInteraction()
                }
            }
        }
        updateRenderLoop()
    }
    private func detachObservers() {
        occlusionObserver.map(NotificationCenter.default.removeObserver)
        didActObserver.map(NotificationCenter.default.removeObserver)
        (occlusionObserver, didActObserver) = (nil, nil)
    }
    /// Cancels timers, cancels fallback polling, detaches observers, and releases any bound `IOSurface`.
    func tearDown() {
        detachObservers()
        stopRendering(releaseSurface: true)
        (controller, device, onInputFeedback, onContentSizeChange) = (nil, nil, nil, nil)
    }

    // MARK: - Actions - Rendering & Pacing

    private func updateRenderLoop() {
        guard shouldRender else { return stopRendering(releaseSurface: true) }
        guard bindIOSurfaceIfAvailable() else {
            surfaceTimer?.cancel()
            (surfaceTimer, currentIntervalNs) = (nil, 0)
            return startFallbackLoopIfNeeded()
        }
        cancelFallbackLoop()
        startSurfaceTimer()
    }

    private func bindIOSurfaceIfAvailable() -> Bool {
        #if canImport(IOSurface)
            guard let controller, let device, device.platform.isAppleSimulator,
                let surface = controller.captureIOSurface(for: device.id)
            else {
                currentSurface = nil
                return false
            }
            let same = currentSurface.map(IOSurfaceGetID) == IOSurfaceGetID(surface)
            let seed = IOSurfaceGetSeed(surface)
            if !same || seed != lastSurfaceSeed {
                (currentSurface, lastSurfaceSeed) = (surface, seed)
                updateContentSize(CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface)))
                if same { lastFrameChangeAt = .now }
                presentOnLayer(surface, forceRefresh: same)
            }
            return true
        #else
            return false
        #endif
    }

    private func startSurfaceTimer() {
        let interval = targetIntervalNs
        if let timer = surfaceTimer {
            if interval != currentIntervalNs { scheduleTimer(timer, intervalNs: interval) }
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.pollIOSurfaceTick() } }
        scheduleTimer(timer, intervalNs: interval)
        surfaceTimer = timer
        timer.resume()
    }

    private func scheduleTimer(_ timer: DispatchSourceTimer, intervalNs: UInt64) {
        currentIntervalNs = intervalNs
        timer.schedule(
            deadline: .now() + .nanoseconds(Int(intervalNs)), repeating: .nanoseconds(Int(intervalNs)),
            leeway: .nanoseconds(Int(min(4_000_000, intervalNs / 8))))
    }

    private func pollIOSurfaceTick() {
        updateRenderLoop()
        if targetIntervalNs != currentIntervalNs, let timer = surfaceTimer {
            scheduleTimer(timer, intervalNs: targetIntervalNs)
        }
    }

    private func cancelFallbackLoop() {
        captureGeneration &+= 1
        fallbackTask?.cancel()
        fallbackTask = nil
    }

    private func startFallbackLoopIfNeeded() {
        guard fallbackTask == nil, let controller, let device else { return }
        let (deviceID, isAppleSimulator) = (device.id, device.platform.isAppleSimulator)
        captureGeneration &+= 1
        let gen = captureGeneration
        fallbackTask = Task { @MainActor [weak self] in
            var ticks = 0
            while !Task.isCancelled, let self, self.captureGeneration == gen, self.shouldRender {
                ticks += 1
                if isAppleSimulator, ticks % 60 == 0, self.bindIOSurfaceIfAvailable() {
                    if self.captureGeneration == gen { self.fallbackTask = nil }
                    return self.startSurfaceTimer()
                }
                if let image = try? await controller.captureFrame(for: deviceID),
                    !Task.isCancelled, self.captureGeneration == gen, self.shouldRender
                {
                    let (hash, size) = (Self.sampleHash(of: image), CGSize(width: image.width, height: image.height))
                    if hash != self.lastFrameHash || size != self.lastContentSize {
                        if self.lastFrameHash != 0 { self.lastFrameChangeAt = .now }
                        self.lastFrameHash = hash
                        self.updateContentSize(size)
                        self.presentOnLayer(image, forceRefresh: false)
                    }
                }
                guard !Task.isCancelled, self.captureGeneration == gen, self.shouldRender else { break }
                let sleepNs = self.fallbackIntervalNs(isAppleSimulator: isAppleSimulator)
                try? await Task.sleep(for: .nanoseconds(sleepNs))
            }
            if let self, self.captureGeneration == gen { self.fallbackTask = nil }
        }
    }

    private func fallbackIntervalNs(isAppleSimulator: Bool) -> UInt64 {
        let base = targetIntervalNs
        guard !isAppleSimulator else { return max(Self.changingIntervalNs, base) }
        return base < Self.idleIntervalNs ? Self.fallbackActiveIntervalNs : Self.fallbackIdleIntervalNs
    }

    private func presentOnLayer(_ contents: Any?, forceRefresh: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Clearing inside one transaction makes WindowServer sample an updated IOSurface seed without blanking.
        if forceRefresh { surfaceLayer.contents = nil }
        surfaceLayer.contents = contents
        CATransaction.commit()
    }

    private func stopRendering(releaseSurface: Bool) {
        surfaceTimer?.cancel()
        (surfaceTimer, currentIntervalNs) = (nil, 0)
        cancelFallbackLoop()
        scrollFlushTask?.cancel()
        (scrollFlushTask, scrollAccum) = (nil, nil)
        guard releaseSurface else { return }
        #if canImport(IOSurface)
            currentSurface = nil
        #endif
        (lastSurfaceSeed, lastFrameHash) = (0, 0)
        presentOnLayer(nil, forceRefresh: false)
    }

    private static func sampleHash(of image: CGImage) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        func mix(_ v: UInt64) { hash = (hash ^ v) &* 1_099_511_628_211 }
        [UInt64(image.width), UInt64(image.height), UInt64(image.bytesPerRow)].forEach(mix)
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return hash }
        let length = CFDataGetLength(data)
        let rowBytes = image.bytesPerRow
        let height = max(1, image.height)
        guard rowBytes >= 8, length >= rowBytes else {
            for offset in stride(from: 0, to: length, by: max(1, length / 64)) { mix(UInt64(ptr[offset])) }
            return hash
        }
        let samples = 64
        let raw = UnsafeRawPointer(ptr)
        let colSlots = (rowBytes - 8) / 8 + 1
        for i in 0..<samples {
            let row = (i * height) / samples
            let offset = row * rowBytes + ((i * 73) % colSlots) * 8
            guard offset + 8 <= length else { continue }
            mix(raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
        }
        return hash
    }

    // MARK: - Actions - Input Dispatch

    private func updateContentSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        lastContentSize = size
        if size != lastReportedContentSize {
            lastReportedContentSize = size
            onContentSizeChange?(size)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive else { return }
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        guard deviceContentRect.contains(local) else { return }
        dragStart = (local, .now)
        noteInteraction()
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        dragStart = nil
        let end = convert(event.locationInWindow, from: nil)
        noteInteraction()
        guard let p1 = normalizedDevicePoint(for: start.point), let p2 = normalizedDevicePoint(for: end) else { return }
        let c = start.time.duration(to: .now).components
        let ms = Int(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
        if hypot(end.x - start.point.x, end.y - start.point.y) < 8 {
            if ms >= Self.longPressThresholdMs {
                dispatchAction(
                    .longPress(
                        durationMs: max(Self.longPressThresholdMs, min(3000, ms)),
                        xNorm: Double(p1.x), yNorm: Double(p1.y)))
            } else {
                dispatchAction(.tap(xNorm: Double(p1.x), yNorm: Double(p1.y)))
            }
        } else {
            dispatchAction(
                .swipe(
                    durationMs: max(80, min(1500, ms)), xNorm: Double(p1.x), yNorm: Double(p1.y),
                    endXNorm: Double(p2.x), endYNorm: Double(p2.y)))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        if event.phase.contains(.cancelled) {
            scrollFlushTask?.cancel()
            (scrollFlushTask, scrollAccum) = (nil, nil)
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        guard let anchor = normalizedDevicePoint(for: local) else { return }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        let dx = event.scrollingDeltaX * scale
        let dy = event.scrollingDeltaY * scale
        noteInteraction()
        if var existing = scrollAccum {
            existing.dx += dx
            existing.dy += dy
            scrollAccum = existing
        } else {
            scrollAccum = (anchor, dx, dy)
        }
        if event.phase.contains(.ended) || hypot(scrollAccum?.dx ?? 0, scrollAccum?.dy ?? 0) >= 240 {
            flushScroll()
        } else if scrollFlushTask == nil {
            scrollFlushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled else { return }
                self?.flushScroll()
            }
        }
    }

    private func flushScroll() {
        scrollFlushTask?.cancel()
        scrollFlushTask = nil
        guard let pending = scrollAccum else { return }
        scrollAccum = nil
        let distance = hypot(pending.dx, pending.dy)
        let r = deviceContentRect
        guard distance >= 6, r.width > 0, r.height > 0 else { return }
        let endX = min(max(pending.anchor.x + pending.dx / r.width, 0), 1)
        let endY = min(max(pending.anchor.y + pending.dy / r.height, 0), 1)
        dispatchAction(
            .swipe(
                durationMs: max(140, min(350, Int(distance * 0.9))),
                xNorm: Double(pending.anchor.x), yNorm: Double(pending.anchor.y),
                endXNorm: Double(endX), endYNorm: Double(endY)))
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.contains(.command), !flags.contains(.control) else { return super.keyDown(with: event) }
        noteInteraction()
        if let keyName = Self.logicalSpecialKeys[event.keyCode] {
            dispatchAction(.key(code: keyName))
        } else if let characters = event.characters, !characters.isEmpty {
            dispatchAction(.type(text: characters))
        }
    }

    private func noteInteraction() {
        lastInteractionAt = .now
        if let timer = surfaceTimer, targetIntervalNs < currentIntervalNs {
            scheduleTimer(timer, intervalNs: targetIntervalNs)
        }
    }

    private func normalizedDevicePoint(for pt: NSPoint) -> CGPoint? {
        let r = deviceContentRect
        guard r.width > 0, r.height > 0 else { return nil }
        return CGPoint(
            x: min(max((pt.x - r.minX) / r.width, 0), 1), y: min(max(1 - (pt.y - r.minY) / r.height, 0), 1))
    }

    private func dispatchAction(_ action: OhmDeviceAction) {
        guard let controller, let deviceID = device?.id else { return }
        let feedback = onInputFeedback
        Task {
            if let result = try? await controller.act(
                deviceID: deviceID, action: action, owner: OrbitDeviceDockView.leaseOwner),
                let feedback
            {
                feedback(result)
            }
        }
    }

    // MARK: - Mutators

    func configure(
        controller: OhmDeviceController, device: OhmDeviceInfo, isActive: Bool, isInteractive: Bool = true,
        onInputFeedback: ((OhmDeviceActionResult) -> Void)?, onContentSizeChange: ((CGSize) -> Void)? = nil
    ) {
        let changed = self.device?.id != device.id || self.device?.isBooted != device.isBooted
        self.controller = controller
        self.device = device
        self.isActive = isActive
        self.isInteractive = isInteractive
        self.onInputFeedback = onInputFeedback
        self.onContentSizeChange = onContentSizeChange
        if !isInteractive, window?.firstResponder === self {
            window?.makeFirstResponder(nil)
        }
        if changed {
            (lastContentSize, lastReportedContentSize, lastInteractionAt, lastFrameChangeAt) = (
                device.screenSize ?? .zero, .zero, nil, nil
            )
            stopRendering(releaseSurface: true)
        }
        updateRenderLoop()
    }
}
