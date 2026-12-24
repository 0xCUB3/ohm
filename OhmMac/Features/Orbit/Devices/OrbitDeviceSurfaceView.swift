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
    // MARK: - Variables

    let controller: OhmDeviceController
    let device: OhmDeviceInfo
    var isActive: Bool = true
    var onInputFeedback: ((OhmDeviceActionResult) -> Void)?

    // MARK: - Actions - Representable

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
    private static let idleIntervalNs: UInt64 = 200_000_000
    private static let interactionBoost: Duration = .milliseconds(1200)
    private static let frameChangeHold: Duration = .milliseconds(500)
    private static let dragThresholdPoints: CGFloat = 8
    private static let surfaceRetryFrames = 60
    private static let androidSpecialKeys: [UInt16: String] = [
        36: "KEYCODE_ENTER", 48: "KEYCODE_TAB", 51: "KEYCODE_DEL", 53: "KEYCODE_ESCAPE",
        76: "KEYCODE_ENTER", 117: "KEYCODE_FORWARD_DEL", 123: "KEYCODE_DPAD_LEFT",
        124: "KEYCODE_DPAD_RIGHT", 125: "KEYCODE_DPAD_DOWN", 126: "KEYCODE_DPAD_UP",
    ]

    // MARK: - Variables

    private let surfaceLayer = CALayer()
    private var controller: OhmDeviceController?
    private var device: OhmDeviceInfo?
    private var isActive = false
    private var onInputFeedback: ((OhmDeviceActionResult) -> Void)?
    #if canImport(IOSurface)
        private var currentSurface: IOSurfaceRef?
        private var lastSurfaceID: IOSurfaceID = 0
    #endif
    private var lastSurfaceSeed: UInt32 = 0
    private var lastFrameHash: UInt64 = 0
    private var lastContentSize: CGSize = .zero
    private var lastInteractionAt: ContinuousClock.Instant?
    private var lastFrameChangeAt: ContinuousClock.Instant?
    private var surfaceTimer: DispatchSourceTimer?
    private var fallbackTask: Task<Void, Never>?
    private var occlusionObserver: NSObjectProtocol?
    private var dragStartPoint: NSPoint?
    private var dragStartTime: ContinuousClock.Instant?
    private var currentIntervalNs: UInt64 = 0
    private var fallbackTickCount = 0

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
        let source = effectiveContentSize
        guard source.width > 0, source.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / source.width, bounds.height / source.height)
        let w = source.width * scale
        let h = source.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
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
        withoutActions { surfaceLayer.frame = bounds }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        removeOcclusionObserver()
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

    override func viewDidHide() {
        super.viewDidHide()
        stopRendering(releaseSurface: true)
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateRenderLoop()
    }

    /// Cancels timers, cancels fallback polling, detaches observers, and releases any bound `IOSurface`.
    func tearDown() {
        removeOcclusionObserver()
        stopRendering(releaseSurface: true)
        controller = nil
        device = nil
        onInputFeedback = nil
    }

    private func removeOcclusionObserver() {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
    }

    // MARK: - Actions - Rendering & Pacing

    private func updateRenderLoop() {
        guard shouldRender else {
            stopRendering(releaseSurface: true)
            return
        }
        if bindIOSurfaceIfAvailable() {
            fallbackTask?.cancel()
            fallbackTask = nil
            startSurfaceTimer()
        } else {
            cancelSurfaceTimer()
            startFallbackLoopIfNeeded()
        }
    }

    private func bindIOSurfaceIfAvailable() -> Bool {
        #if canImport(IOSurface)
            guard let controller, let device, device.platform.isAppleSimulator,
                let surface = controller.captureIOSurface(for: device.id)
            else {
                currentSurface = nil
                lastSurfaceID = 0
                return false
            }
            let surfaceID = IOSurfaceGetID(surface)
            let seed = IOSurfaceGetSeed(surface)
            let isNewSurface = currentSurface == nil || surfaceID != lastSurfaceID
            if isNewSurface || seed != lastSurfaceSeed {
                currentSurface = surface
                lastSurfaceID = surfaceID
                lastSurfaceSeed = seed
                lastContentSize = CGSize(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface))
                if !isNewSurface { lastFrameChangeAt = .now }
                presentOnLayer(surface, forceRefresh: !isNewSurface)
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
        let leewayNs = min(4_000_000, intervalNs / 8)
        timer.schedule(
            deadline: .now() + .nanoseconds(Int(intervalNs)),
            repeating: .nanoseconds(Int(intervalNs)), leeway: .nanoseconds(Int(leewayNs)))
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

    private func startFallbackLoopIfNeeded() {
        guard fallbackTask == nil, let controller, let device else { return }
        let deviceID = device.id
        let isAppleSimulator = device.platform.isAppleSimulator
        fallbackTickCount = 0
        fallbackTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.shouldRender {
                if isAppleSimulator {
                    self.fallbackTickCount += 1
                    if self.fallbackTickCount % Self.surfaceRetryFrames == 0, self.bindIOSurfaceIfAvailable() {
                        self.fallbackTask = nil
                        self.startSurfaceTimer()
                        return
                    }
                }
                if let image = try? await controller.captureFrame(for: deviceID),
                    !Task.isCancelled, self.shouldRender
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
                guard !Task.isCancelled, self.shouldRender else { break }
                try? await Task.sleep(for: .nanoseconds(max(Self.changingIntervalNs, self.targetIntervalNs)))
            }
            self?.fallbackTask = nil
        }
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private func presentOnLayer(_ contents: Any?, forceRefresh: Bool) {
        withoutActions {
            // Reassigning the same IOSurface pointer is a no-op in CALayer; clearing inside one
            // transaction makes WindowServer sample the updated seed without flashing a blank frame.
            if forceRefresh { surfaceLayer.contents = nil }
            surfaceLayer.contents = contents
        }
    }

    private func cancelSurfaceTimer() {
        surfaceTimer?.cancel()
        surfaceTimer = nil
        currentIntervalNs = 0
    }

    private func stopRendering(releaseSurface: Bool) {
        cancelSurfaceTimer()
        fallbackTask?.cancel()
        fallbackTask = nil
        guard releaseSurface else { return }
        #if canImport(IOSurface)
            currentSurface = nil
            lastSurfaceID = 0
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
        guard let cfData = image.dataProvider?.data, let ptr = CFDataGetBytePtr(cfData) else { return hash }
        let length = CFDataGetLength(cfData)
        guard length > 0 else { return hash }
        let step = max(1, length / 64)
        var offset = 0
        while offset < length {
            mix(UInt64(ptr[offset]))
            offset += step
        }
        return hash
    }

    // MARK: - Actions - Input Dispatch

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        guard deviceContentRect.contains(local) else { return }
        dragStartPoint = local
        dragStartTime = .now
        noteInteraction()
    }

    override func mouseDragged(with event: NSEvent) { noteInteraction() }

    override func mouseUp(with event: NSEvent) {
        guard let start = dragStartPoint else { return }
        let startTime = dragStartTime
        dragStartPoint = nil
        dragStartTime = nil
        let end = convert(event.locationInWindow, from: nil)
        noteInteraction()
        guard let p1 = devicePoint(for: start), let p2 = devicePoint(for: end) else { return }
        if hypot(end.x - start.x, end.y - start.y) < Self.dragThresholdPoints {
            dispatchAction(.tap(x: p1.x, y: p1.y))
        } else {
            let ms =
                startTime.map {
                    let c = $0.duration(to: .now).components
                    return Int(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
                } ?? 300
            dispatchAction(.swipe(x1: p1.x, y1: p1.y, x2: p2.x, y2: p2.y, durationMs: max(80, min(1500, ms))))
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.contains(.command), !flags.contains(.control) else { return super.keyDown(with: event) }
        noteInteraction()
        if let keyCode = Self.androidSpecialKeys[event.keyCode] {
            dispatchAction(.key(code: keyCode))
        } else if let characters = event.characters, !characters.isEmpty {
            dispatchAction(.type(text: characters))
        }
    }

    private func noteInteraction() {
        lastInteractionAt = .now
        let next = targetIntervalNs
        if let timer = surfaceTimer, next < currentIntervalNs { scheduleTimer(timer, intervalNs: next) }
    }

    private func devicePoint(for viewPoint: NSPoint) -> CGPoint? {
        let rect = deviceContentRect
        guard rect.width > 0, rect.height > 0 else { return nil }
        let nx = min(max((viewPoint.x - rect.minX) / rect.width, 0), 1)
        let ny = min(max(1.0 - ((viewPoint.y - rect.minY) / rect.height), 0), 1)
        let size = effectiveContentSize
        return size.width > 0 && size.height > 0
            ? CGPoint(x: nx * size.width, y: ny * size.height) : CGPoint(x: nx, y: ny)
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
