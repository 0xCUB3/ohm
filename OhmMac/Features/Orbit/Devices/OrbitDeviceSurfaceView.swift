import AppKit
import Carbon.HIToolbox
import CoreGraphics
import OhmAgentRuntime
import SwiftUI

#if canImport(IOSurface)
    import IOSurface
#endif

/// Picture and input source for `OrbitDeviceSurfaceView` and `OrbitDeviceDockView`, shared by local
/// simulators/emulators and remote ones streamed over `AskTakeoverController`.
@MainActor
enum OrbitDeviceSource {
    case local(controller: OhmDeviceController, device: OhmDeviceInfo)
    case remote(controller: AskTakeoverController, device: AskRemoteSurface, hostName: String)

    var identity: String {
        switch self {
        case .local(_, let device): "local:\(device.id)"
        case .remote(_, let device, _): "remote:\(device.id.uuidString)"
        }
    }

    var isReady: Bool {
        switch self {
        case .local(_, let device): device.isBooted
        case .remote(let controller, _, _): controller.phase == .live && controller.hasPicture
        }
    }

    var isRemote: Bool { if case .remote = self { true } else { false } }

    var hasBackButton: Bool {
        switch self {
        case .local(_, let device): device.platform.isAndroid
        case .remote(_, let device, _): device.hasBackButton
        }
    }

    var screenSize: CGSize {
        switch self {
        case .local(_, let device): device.screenSize ?? .zero
        case .remote(let controller, _, _): controller.hasPicture ? controller.pictureSize : .zero
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .local(_, let device): device.name
        case .remote(_, let device, let hostName): String(localized: "\(device.title) on \(hostName)")
        }
    }
}

/// Single-window NSView bridge presenting a booted device's framebuffer with zero-copy `IOSurface`
/// binding on Apple Simulators, an adaptive `CGImage` fallback elsewhere (such as Android emulators),
/// or the live H.264/still `CALayer` of a remote simulator streamed through `AskTakeoverController`.
struct OrbitDeviceSurfaceView: NSViewRepresentable {
    let source: OrbitDeviceSource
    var isActive: Bool = true
    var isInteractive: Bool = true
    var onInputFeedback: ((OhmDeviceActionResult) -> Void)?
    var onContentSizeChange: ((CGSize) -> Void)?

    func makeNSView(context: Context) -> OrbitDeviceSurfaceHostView { OrbitDeviceSurfaceHostView(frame: .zero) }
    func updateNSView(_ view: OrbitDeviceSurfaceHostView, context: Context) {
        view.configure(
            source: source, isActive: isActive, isInteractive: isInteractive,
            onInputFeedback: onInputFeedback, onContentSizeChange: onContentSizeChange)
    }
    static func dismantleNSView(_ view: OrbitDeviceSurfaceHostView, coordinator: ()) { view.tearDown() }
}

/// Backing `NSView` owning the zero-copy `CALayer` surface (or mounting a remote `AskLivePicture` layer),
/// adaptive pacing timer, visibility observers, and direct pointer/keyboard input routing.
/// Holds zero timers, tasks, or `IOSurface` handles when idle.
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
        115: "home", 117: "forwarddelete", 123: "left", 124: "right", 125: "down", 126: "up",
    ]

    // MARK: - Variables

    private let surfaceLayer = CALayer()
    private var source: OrbitDeviceSource?
    private weak var remotePictureLayer: CALayer?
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
    private var remotePressButton: Int?
    private var scrollAccum: (anchor: CGPoint, dx: CGFloat, dy: CGFloat)?
    private var scrollFlushTask: Task<Void, Never>?
    private var currentIntervalNs: UInt64 = 0

    override var acceptsFirstResponder: Bool { isInteractive }

    /// Whether keyboard events (including Escape and `⌘H`/`⌘⌫`) should reach the remote simulator.
    var sendsKeysToRemote: Bool {
        guard isInteractive, case .remote(let controller, _, _) = source else { return false }
        return controller.acceptsInput
    }

    private var localContext: (controller: OhmDeviceController, device: OhmDeviceInfo)? {
        if case .local(let controller, let device) = source { (controller, device) } else { nil }
    }
    private var remoteContext: (controller: AskTakeoverController, device: AskRemoteSurface, hostName: String)? {
        if case .remote(let controller, let device, let hostName) = source {
            (controller, device, hostName)
        } else {
            nil
        }
    }
    private var shouldRenderLocal: Bool {
        isActive && localContext?.device.isBooted == true && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true
    }
    private var deviceContentRect: CGRect {
        let s =
            lastContentSize.width > 0 && lastContentSize.height > 0 ? lastContentSize : (source?.screenSize ?? .zero)
        guard s.width > 0, s.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let k = min(bounds.width / s.width, bounds.height / s.height)
        return CGRect(
            x: bounds.midX - s.width * k / 2, y: bounds.midY - s.height * k / 2,
            width: s.width * k, height: s.height * k)
    }
    private var targetIntervalNs: UInt64 {
        let now = ContinuousClock.now
        if let t = lastInteractionAt, t.duration(to: now) < Self.interactionBoost { return Self.activeIntervalNs }
        if let t = lastFrameChangeAt, t.duration(to: now) < Self.frameChangeHold { return Self.changingIntervalNs }
        return Self.idleIntervalNs
    }

    // MARK: - Initializers

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        surfaceLayer.contentsGravity = .resizeAspect
        surfaceLayer.backgroundColor = NSColor.clear.cgColor
        surfaceLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(surfaceLayer)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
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
        layoutRemotePicture()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutRemotePicture()
    }
    override func viewDidHide() {
        super.viewDidHide()
        stopRendering(releaseSurface: true)
        releaseRemoteInputs()
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateRenderLoop()
    }
    override func mouseDragged(with event: NSEvent) {
        noteInteraction()
        if let remote = remoteContext, remotePressButton == 0 {
            let local = convert(event.locationInWindow, from: nil)
            if let point = normalizedDevicePoint(for: local) {
                remote.controller.sendInput(
                    AskTakeoverInput(
                        kind: .pointerMove, u: Double(point.x), v: Double(point.y), button: 0,
                        clickCount: max(1, min(3, event.clickCount))))
            }
        }
    }
    override func rightMouseDragged(with event: NSEvent) {
        noteInteraction()
        if let remote = remoteContext, remotePressButton == 1 {
            let local = convert(event.locationInWindow, from: nil)
            if let point = normalizedDevicePoint(for: local) {
                remote.controller.sendInput(
                    AskTakeoverInput(
                        kind: .pointerMove, u: Double(point.x), v: Double(point.y), button: 1,
                        clickCount: max(1, min(3, event.clickCount))))
            }
        }
    }
    override func resignFirstResponder() -> Bool {
        releaseRemoteInputs()
        return super.resignFirstResponder()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        detachObservers()
        if newWindow == nil {
            stopRendering(releaseSurface: true)
            releaseRemoteInputs()
        }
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
                    guard let self, self.shouldRenderLocal, actedID == self.localContext?.device.id else { return }
                    self.noteInteraction()
                }
            }
        }
        updateRenderLoop()
        layoutRemotePicture()
    }
    private func detachObservers() {
        occlusionObserver.map(NotificationCenter.default.removeObserver)
        didActObserver.map(NotificationCenter.default.removeObserver)
        (occlusionObserver, didActObserver) = (nil, nil)
    }
    private func releaseRemoteInputs() {
        remotePressButton = nil
        remoteContext?.controller.releaseInputs()
    }
    private func detachRemotePictureLayer() {
        if let layer = remotePictureLayer, layer.superlayer === self.layer {
            layer.removeFromSuperlayer()
        }
        remotePictureLayer = nil
    }
    /// Cancels timers, cancels fallback polling, detaches observers, and releases any bound `IOSurface`.
    /// A remote `AskLivePicture` layer is only detached (never cleared), so collapsing or expanding keeps it live.
    func tearDown() {
        detachObservers()
        stopRendering(releaseSurface: true)
        releaseRemoteInputs()
        detachRemotePictureLayer()
        (source, onInputFeedback, onContentSizeChange) = (nil, nil, nil)
    }

    // MARK: - Actions - Rendering & Pacing

    private func updateRenderLoop() {
        if let remote = remoteContext {
            stopRendering(releaseSurface: true)
            if isActive {
                let pictureLayer = remote.controller.picture.layer
                if pictureLayer.superlayer !== self.layer {
                    self.layer?.addSublayer(pictureLayer)
                }
                remotePictureLayer = pictureLayer
                layoutRemotePicture()
            } else {
                detachRemotePictureLayer()
            }
            return
        }
        detachRemotePictureLayer()
        guard shouldRenderLocal else { return stopRendering(releaseSurface: true) }
        guard bindIOSurfaceIfAvailable() else {
            surfaceTimer?.cancel()
            (surfaceTimer, currentIntervalNs) = (nil, 0)
            return startFallbackLoopIfNeeded()
        }
        cancelFallbackLoop()
        startSurfaceTimer()
    }

    private func layoutRemotePicture() {
        guard let remote = remoteContext else { return }
        if remote.controller.hasPicture {
            updateContentSize(remote.controller.pictureSize)
        }
        let rect = deviceContentRect
        remote.controller.picture.place(in: rect)
        if isInteractive, rect.width >= 1, rect.height >= 1 {
            let scale = window?.backingScaleFactor ?? 2
            remote.controller.setViewport(CGSize(width: rect.width * scale, height: rect.height * scale))
        }
    }

    private func bindIOSurfaceIfAvailable() -> Bool {
        #if canImport(IOSurface)
            guard let local = localContext, local.device.platform.isAppleSimulator,
                let surface = local.controller.captureIOSurface(for: local.device.id)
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
        guard fallbackTask == nil, let local = localContext else { return }
        let (deviceID, isAppleSimulator) = (local.device.id, local.device.platform.isAppleSimulator)
        captureGeneration &+= 1
        let gen = captureGeneration
        fallbackTask = Task { @MainActor [weak self] in
            var ticks = 0
            while !Task.isCancelled, let self, self.captureGeneration == gen, self.shouldRenderLocal {
                ticks += 1
                if isAppleSimulator, ticks % 60 == 0, self.bindIOSurfaceIfAvailable() {
                    if self.captureGeneration == gen { self.fallbackTask = nil }
                    return self.startSurfaceTimer()
                }
                if let image = try? await local.controller.captureFrame(for: deviceID),
                    !Task.isCancelled, self.captureGeneration == gen, self.shouldRenderLocal
                {
                    let (hash, size) = (Self.sampleHash(of: image), CGSize(width: image.width, height: image.height))
                    if hash != self.lastFrameHash || size != self.lastContentSize {
                        if self.lastFrameHash != 0 { self.lastFrameChangeAt = .now }
                        self.lastFrameHash = hash
                        self.updateContentSize(size)
                        self.presentOnLayer(image, forceRefresh: false)
                    }
                }
                guard !Task.isCancelled, self.captureGeneration == gen, self.shouldRenderLocal else { break }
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
        if let remote = remoteContext {
            guard remote.controller.acceptsInput, let pt = normalizedDevicePoint(for: local) else { return }
            remotePressButton = 0
            remote.controller.sendInput(
                AskTakeoverInput(
                    kind: .pointerDown, u: Double(pt.x), v: Double(pt.y), button: 0,
                    clickCount: max(1, min(3, event.clickCount))))
            return
        }
        dragStart = (local, .now)
        noteInteraction()
    }

    override func mouseUp(with event: NSEvent) {
        if let remote = remoteContext {
            guard remotePressButton == 0 else { return }
            remotePressButton = nil
            let local = convert(event.locationInWindow, from: nil)
            if let pt = normalizedDevicePoint(for: local) {
                remote.controller.sendInput(
                    AskTakeoverInput(
                        kind: .pointerUp, u: Double(pt.x), v: Double(pt.y), button: 0,
                        clickCount: max(1, min(3, event.clickCount))))
            }
            return
        }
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

    override func rightMouseDown(with event: NSEvent) {
        guard isInteractive, let remote = remoteContext, remote.controller.acceptsInput else {
            return super.rightMouseDown(with: event)
        }
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        guard deviceContentRect.contains(local), let pt = normalizedDevicePoint(for: local) else { return }
        remotePressButton = 1
        remote.controller.sendInput(
            AskTakeoverInput(
                kind: .pointerDown, u: Double(pt.x), v: Double(pt.y), button: 1,
                clickCount: max(1, min(3, event.clickCount))))
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let remote = remoteContext, remotePressButton == 1 else { return super.rightMouseUp(with: event) }
        remotePressButton = nil
        let local = convert(event.locationInWindow, from: nil)
        if let pt = normalizedDevicePoint(for: local) {
            remote.controller.sendInput(
                AskTakeoverInput(
                    kind: .pointerUp, u: Double(pt.x), v: Double(pt.y), button: 1,
                    clickCount: max(1, min(3, event.clickCount))))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        if let remote = remoteContext {
            guard isInteractive, remote.controller.acceptsInput else { return }
            let local = convert(event.locationInWindow, from: nil)
            guard let anchor = normalizedDevicePoint(for: local) else { return }
            let scale: Double = event.hasPreciseScrollingDeltas ? 1 : 12
            remote.controller.sendInput(
                AskTakeoverInput(
                    kind: .scroll, u: Double(anchor.x), v: Double(anchor.y),
                    deltaX: Double(event.scrollingDeltaX) * scale, deltaY: Double(event.scrollingDeltaY) * scale))
            return
        }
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

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard sendsKeysToRemote, window?.firstResponder === self, event.type == .keyDown,
            event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            let remote = remoteContext
        else { return super.performKeyEquivalent(with: event) }
        switch Int(event.keyCode) {
        case kVK_ANSI_H:
            remote.controller.sendInputs(AskTakeoverInput.deviceHome)
            return true
        case kVK_Delete where remote.device.hasBackButton:
            remote.controller.sendInputs(AskTakeoverInput.deviceBack)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.contains(.command), !flags.contains(.control) else { return super.keyDown(with: event) }
        if let remote = remoteContext {
            guard remote.controller.acceptsInput else { return }
            if Self.logicalSpecialKeys[event.keyCode] != nil {
                remote.controller.sendInput(AskTakeoverInput(kind: .keyDown, keyCode: event.keyCode))
                remote.controller.sendInput(AskTakeoverInput(kind: .keyUp, keyCode: event.keyCode))
            } else if let characters = event.characters, !characters.isEmpty {
                remote.controller.sendInput(AskTakeoverInput(kind: .text, text: characters))
            }
            return
        }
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
        guard let local = localContext else { return }
        let feedback = onInputFeedback
        Task {
            if let result = try? await local.controller.act(
                deviceID: local.device.id, action: action, owner: OrbitDeviceDockView.leaseOwner),
                let feedback
            {
                feedback(result)
            }
        }
    }

    // MARK: - Mutators

    func configure(
        source: OrbitDeviceSource, isActive: Bool, isInteractive: Bool = true,
        onInputFeedback: ((OhmDeviceActionResult) -> Void)?, onContentSizeChange: ((CGSize) -> Void)? = nil
    ) {
        let changed = self.source?.identity != source.identity || self.source?.isReady != source.isReady
        let modeChanged = self.source?.isRemote != source.isRemote
        self.source = source
        self.isActive = isActive
        self.isInteractive = isInteractive
        self.onInputFeedback = onInputFeedback
        self.onContentSizeChange = onContentSizeChange
        setAccessibilityLabel(source.accessibilityLabel)
        if !isInteractive, window?.firstResponder === self {
            window?.makeFirstResponder(nil)
        }
        if modeChanged || changed {
            if modeChanged {
                releaseRemoteInputs()
                detachRemotePictureLayer()
            }
            (lastContentSize, lastReportedContentSize, lastInteractionAt, lastFrameChangeAt) = (
                source.screenSize, .zero, nil, nil
            )
            stopRendering(releaseSurface: true)
        }
        updateRenderLoop()
    }
}
