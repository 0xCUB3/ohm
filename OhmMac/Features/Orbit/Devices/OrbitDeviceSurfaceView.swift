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
    var onInputFeedback: ((OhmDeviceActionResult) -> Void)?

    func makeNSView(context: Context) -> OrbitDeviceSurfaceHostView { OrbitDeviceSurfaceHostView(frame: .zero) }
    func updateNSView(_ view: OrbitDeviceSurfaceHostView, context: Context) {
        view.configure(controller: controller, device: device, isActive: isActive, onInputFeedback: onInputFeedback)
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
    private var onInputFeedback: ((OhmDeviceActionResult) -> Void)?
    #if canImport(IOSurface)
        private var currentSurface: IOSurfaceRef?
    #endif
    private var lastSurfaceSeed: UInt32 = 0
    private var lastFrameHash: UInt64 = 0
    private var lastContentSize: CGSize = .zero
    private var lastInteractionAt: ContinuousClock.Instant?
    private var lastFrameChangeAt: ContinuousClock.Instant?
    private var surfaceTimer: DispatchSourceTimer?
    private var fallbackTask: Task<Void, Never>?
    private var captureGeneration: UInt64 = 0
    private var occlusionObserver: NSObjectProtocol?
    private var dragStart: (point: NSPoint, time: ContinuousClock.Instant)?
    private var currentIntervalNs: UInt64 = 0

    override var acceptsFirstResponder: Bool { true }

    private var shouldRender: Bool {
        guard isActive, device?.isBooted == true, controller != nil, let window, !isHiddenOrHasHiddenAncestor
        else { return false }
        return window.occlusionState.contains(.visible)
    }

    private var effectiveContentSize: CGSize {
        lastContentSize.width > 0 && lastContentSize.height > 0 ? lastContentSize : (device?.screenSize ?? .zero)
    }

    private var targetIntervalNs: UInt64 {
        let now = ContinuousClock.now
        if let lastInteractionAt, lastInteractionAt.duration(to: now) < Self.interactionBoost {
            return Self.activeIntervalNs
        }
        if let lastFrameChangeAt, lastFrameChangeAt.duration(to: now) < Self.frameChangeHold {
            return Self.changingIntervalNs
        }
        return Self.idleIntervalNs
    }

    private var deviceContentRect: CGRect {
        let s = effectiveContentSize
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
        occlusionObserver.map(NotificationCenter.default.removeObserver)
        occlusionObserver = nil
        if newWindow == nil { stopRendering(releaseSurface: true) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.updateRenderLoop() } }
        }
        updateRenderLoop()
    }

    /// Cancels timers, cancels fallback polling, detaches observers, and releases any bound `IOSurface`.
    func tearDown() {
        occlusionObserver.map(NotificationCenter.default.removeObserver)
        occlusionObserver = nil
        stopRendering(releaseSurface: true)
        controller = nil
        device = nil
        onInputFeedback = nil
    }

    // MARK: - Actions - Rendering & Pacing

    private func updateRenderLoop() {
        guard shouldRender else { return stopRendering(releaseSurface: true) }
        guard bindIOSurfaceIfAvailable() else {
            cancelSurfaceTimer()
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
            let sameSurface = currentSurface.map(IOSurfaceGetID) == IOSurfaceGetID(surface)
            let seed = IOSurfaceGetSeed(surface)
            if !sameSurface || seed != lastSurfaceSeed {
                currentSurface = surface
                lastSurfaceSeed = seed
                lastContentSize = CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
                if sameSurface { lastFrameChangeAt = .now }
                presentOnLayer(surface, forceRefresh: sameSurface)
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
        guard shouldRender else { return stopRendering(releaseSurface: true) }
        guard bindIOSurfaceIfAvailable() else {
            cancelSurfaceTimer()
            return startFallbackLoopIfNeeded()
        }
        let next = targetIntervalNs
        if next != currentIntervalNs, let timer = surfaceTimer { scheduleTimer(timer, intervalNs: next) }
    }

    private func cancelFallbackLoop() {
        captureGeneration &+= 1
        fallbackTask?.cancel()
        fallbackTask = nil
    }

    private func startFallbackLoopIfNeeded() {
        guard fallbackTask == nil, let controller, let device else { return }
        let deviceID = device.id
        let isAppleSimulator = device.platform.isAppleSimulator
        captureGeneration &+= 1
        let generation = captureGeneration
        fallbackTask = Task { @MainActor [weak self] in
            var ticks = 0
            while !Task.isCancelled, let self, self.captureGeneration == generation, self.shouldRender {
                ticks += 1
                if isAppleSimulator, ticks % 60 == 0, self.bindIOSurfaceIfAvailable() {
                    if self.captureGeneration == generation { self.fallbackTask = nil }
                    return self.startSurfaceTimer()
                }
                if let image = try? await controller.captureFrame(for: deviceID),
                    !Task.isCancelled, self.captureGeneration == generation, self.shouldRender
                {
                    let hash = Self.sampleHash(of: image)
                    let size = CGSize(width: image.width, height: image.height)
                    if hash != self.lastFrameHash || size != self.lastContentSize {
                        if self.lastFrameHash != 0 { self.lastFrameChangeAt = .now }
                        self.lastFrameHash = hash
                        self.lastContentSize = size
                        self.presentOnLayer(image, forceRefresh: false)
                    }
                }
                guard !Task.isCancelled, self.captureGeneration == generation, self.shouldRender else { break }
                try? await Task.sleep(for: .nanoseconds(max(Self.changingIntervalNs, self.targetIntervalNs)))
            }
            if let self, self.captureGeneration == generation { self.fallbackTask = nil }
        }
    }

    private func presentOnLayer(_ contents: Any?, forceRefresh: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Reassigning the same IOSurface pointer is a no-op in CALayer; clearing inside one
        // transaction makes WindowServer sample the updated seed without flashing a blank frame.
        if forceRefresh { surfaceLayer.contents = nil }
        surfaceLayer.contents = contents
        CATransaction.commit()
    }

    private func cancelSurfaceTimer() {
        surfaceTimer?.cancel()
        surfaceTimer = nil
        currentIntervalNs = 0
    }

    private func stopRendering(releaseSurface: Bool) {
        cancelSurfaceTimer()
        cancelFallbackLoop()
        guard releaseSurface else { return }
        #if canImport(IOSurface)
            currentSurface = nil
        #endif
        lastSurfaceSeed = 0
        lastFrameHash = 0
        presentOnLayer(nil, forceRefresh: false)
    }

    private static func sampleHash(of image: CGImage) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        func mix(_ value: UInt64) { hash = (hash ^ value) &* 1_099_511_628_211 }
        mix(UInt64(image.width))
        mix(UInt64(image.height))
        mix(UInt64(image.bytesPerRow))
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return hash }
        let length = CFDataGetLength(data)
        for offset in stride(from: 0, to: length, by: max(1, length / 64)) { mix(UInt64(ptr[offset])) }
        return hash
    }

    // MARK: - Actions - Input Dispatch

    override func mouseDown(with event: NSEvent) {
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
        guard let p1 = normalizedDevicePoint(for: start.point), let p2 = normalizedDevicePoint(for: end) else {
            return
        }
        if hypot(end.x - start.point.x, end.y - start.point.y) < 8 {
            dispatchAction(.tap(xNorm: Double(p1.x), yNorm: Double(p1.y)))
        } else {
            let c = start.time.duration(to: .now).components
            let ms = Int(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
            dispatchAction(
                .swipe(
                    durationMs: max(80, min(1500, ms)),
                    xNorm: Double(p1.x), yNorm: Double(p1.y),
                    endXNorm: Double(p2.x), endYNorm: Double(p2.y)))
        }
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
        let next = targetIntervalNs
        if let timer = surfaceTimer, next < currentIntervalNs { scheduleTimer(timer, intervalNs: next) }
    }

    private func normalizedDevicePoint(for viewPoint: NSPoint) -> CGPoint? {
        let rect = deviceContentRect
        guard rect.width > 0, rect.height > 0 else { return nil }
        let nx = min(max((viewPoint.x - rect.minX) / rect.width, 0), 1)
        let ny = min(max(1.0 - ((viewPoint.y - rect.minY) / rect.height), 0), 1)
        return CGPoint(x: nx, y: ny)
    }

    private func dispatchAction(_ action: OhmDeviceAction) {
        guard let controller, let deviceID = device?.id else { return }
        let feedback = onInputFeedback
        Task {
            if let result = try? await controller.act(deviceID: deviceID, action: action), let feedback {
                feedback(result)
            }
        }
    }

    // MARK: - Mutators

    func configure(
        controller: OhmDeviceController, device: OhmDeviceInfo, isActive: Bool,
        onInputFeedback: ((OhmDeviceActionResult) -> Void)?
    ) {
        let changedDevice = self.device?.id != device.id || self.device?.isBooted != device.isBooted
        self.controller = controller
        self.device = device
        self.isActive = isActive
        self.onInputFeedback = onInputFeedback
        if changedDevice {
            lastContentSize = device.screenSize ?? .zero
            lastInteractionAt = nil
            lastFrameChangeAt = nil
            stopRendering(releaseSurface: true)
        }
        updateRenderLoop()
    }
}
