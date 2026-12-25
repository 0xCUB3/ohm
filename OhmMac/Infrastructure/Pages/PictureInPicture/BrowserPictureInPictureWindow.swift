import AppKit
import Observation
import SwiftUI

/// One floating surface for video from either engine; playback and source activation stay with the supplying engine.
@MainActor
final class BrowserPictureInPictureWindow: NSPanel {
    // MARK: - Types

    private struct PointerSample {
        let location: CGPoint
        let time: TimeInterval
    }

    private struct Drag {
        let original: CGRect
        let visibleFrame: CGRect
        let start: CGPoint
        let horizontalEdge: CGFloat
        let verticalEdge: CGFloat
        var didResize = false
        var samples: [PointerSample] = []

        var resizes: Bool { horizontalEdge != 0 || verticalEdge != 0 }

        mutating func record(_ sample: PointerSample) {
            samples.removeAll { sample.time - $0.time > 0.12 }
            samples.append(sample)
        }

        /// Only the final 120 ms of movement determines a throw; pausing cancels it.
        func flick(at release: PointerSample) -> CGVector? {
            guard let last = samples.last, release.time - last.time < 0.075,
                let first = samples.first(where: { release.time - $0.time <= 0.12 })
            else { return nil }
            let elapsed = release.time - first.time
            let dx = release.location.x - first.location.x
            let dy = release.location.y - first.location.y
            let distance = hypot(dx, dy)
            guard elapsed > 0, distance >= 42, distance / elapsed >= 950 else { return nil }
            return CGVector(dx: dx / elapsed, dy: dy / elapsed)
        }
    }

    private struct FrameAnimation {
        let from: CGRect
        let to: CGRect
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
        let completion: @MainActor () -> Void
    }

    /// Breaks the retain cycle between `CADisplayLink` and the window.
    @MainActor
    private final class DisplayLinkTarget: NSObject {
        weak var window: BrowserPictureInPictureWindow?
        init(window: BrowserPictureInPictureWindow) { self.window = window }
        @objc func step(_ link: CADisplayLink) { window?.stepFrameAnimation(link) }
    }

    /// Acts on the first click even while the panel is not key, matching system PiP.
    private final class ControlHost<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private final class PointerSurface: NSView {
        weak var player: BrowserPictureInPictureWindow?
        var controls: [NSView] = []
        private var tracking: NSTrackingArea?

        override func layout() {
            super.layout()
            player?.layoutContent()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let next = NSTrackingArea(
                rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved], owner: self)
            addTrackingArea(next)
            tracking = next
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            guard bounds.contains(local) else { return nil }
            if player?.isResizePoint(local) == true { return self }
            let hit = controls.first { !$0.isHidden && $0.alphaValue > 0.01 && $0.frame.contains(local) }
            if player?.controlsVisible == true, let hit { return hit.hitTest(local) ?? hit }
            return self
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseEntered(with event: NSEvent) {
            player?.setPointerInside(true)
            player?.resizeCursor(at: convert(event.locationInWindow, from: nil)).set()
        }
        override func mouseExited(with event: NSEvent) {
            player?.setPointerInside(false)
            if player?.drag?.resizes != true { NSCursor.arrow.set() }
        }
        override func mouseMoved(with event: NSEvent) {
            player?.resizeCursor(at: convert(event.locationInWindow, from: nil)).set()
        }
        override func mouseDown(with event: NSEvent) { player?.beginDrag(with: event) }
        override func mouseDragged(with event: NSEvent) { player?.moveDrag(with: event) }
        override func mouseUp(with event: NSEvent) { player?.endDrag(with: event) }
    }

    // MARK: - Static Variables

    static let inset: CGFloat = 12
    static let minimumWidth: CGFloat = 180
    private static let resizeMargin: CGFloat = 8
    private static let initialWidth: CGFloat = 360
    private static let flyDuration: CFTimeInterval = 0.26
    private static let settleDuration: CFTimeInterval = 0.18
    private static let controlsFadeDuration: TimeInterval = 0.14
    private static let controlInset: CGFloat = 8
    private static let controlGap: CGFloat = 4

    // MARK: - Variables

    let videoContainer = NSView()
    private let surface = PointerSurface()
    private let backdrop = NSHostingView(rootView: Color.black)
    let playback = BrowserPictureInPicturePlayback()
    private var top: NSView?
    private var transport: NSView?
    private var timeline: NSView?
    private var controls: [NSView] { [top, transport, timeline].compactMap(\.self) }
    private var frameAppearance: BrowserDeviceAppearanceStore.PictureInPictureAppearance
    private var borderWidth: CGFloat { frameAppearance.borderWidth }
    private var refreshPending = false
    private weak var video: NSView?
    private var aspect: CGFloat
    private var pendingAspectReconcile = false
    private var drag: Drag?
    private var destination: CGRect
    private var frameAnimation: FrameAnimation?
    private var displayLink: CADisplayLink?
    private var isPresenting = false
    private var pointerIsInside = false
    private var controlsVisible = false
    var onPlayback: (Bool) -> Void = { _ in }
    var onSkip: (TimeInterval) -> Void = { _ in }
    var onRestore: () -> Void = {}
    var onClose: () -> Void = {}

    var restingFrame: CGRect { isPresenting || frameAnimation != nil ? destination : frame }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // MARK: - Initializers

    init(videoSize: CGSize, restingFrame: CGRect?, sourceScreen: NSScreen?) {
        let workArea =
            restingFrame.flatMap { Self.screen(containing: CGPoint(x: $0.midX, y: $0.midY)) }?.visibleFrame
            ?? sourceScreen?.visibleFrame ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 960, height: 640)
        let appearance = BrowserDeviceAppearanceStore.shared.pictureInPictureAppearance
        aspect = Self.aspect(of: videoSize)
        frameAppearance = appearance
        let border = appearance.borderWidth * 2
        let width = min(
            restingFrame?.width ?? Self.initialWidth, workArea.width, (workArea.height - border) * aspect + border)
        let size = CGSize(width: width, height: (width - border) / aspect + border)
        let start =
            restingFrame?.origin ?? CGPoint(x: workArea.maxX - size.width - Self.inset, y: workArea.minY + Self.inset)
        destination = Self.contained(CGRect(origin: start, size: size), in: workArea)
        super.init(
            contentRect: destination, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = String(localized: "Picture in Picture")
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        level = .floating
        // Mission Control can hide ordinary windows; keep PiP visible through desktop switches.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .participatesInCycle, .canJoinAllApplications]
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        surface.frame = CGRect(origin: .zero, size: destination.size)
        surface.player = self
        for view in [surface, videoContainer] {
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.black.cgColor
            view.layer?.masksToBounds = true
        }
        backdrop.frame = surface.bounds
        surface.addSubview(backdrop)
        surface.addSubview(videoContainer)
        contentView = surface
        let actions = controlActions
        top = ControlHost(rootView: BrowserPictureInPictureControls.Top(actions: actions))
        transport = ControlHost(
            rootView: BrowserPictureInPictureControls.Transport(playback: playback, actions: actions))
        timeline = ControlHost(rootView: BrowserPictureInPictureControls.Timeline(playback: playback, actions: actions))
        for control in controls {
            control.alphaValue = 0
            surface.addSubview(control)
        }
        surface.controls = controls
        layoutContent()
        observeAppearance()
        observePlayback()
    }

    // MARK: - Actions - Presentation

    func present(_ view: NSView, from sourceFrame: CGRect?) {
        cancelFrameAnimation()
        video = view
        if let sourceFrame, !sourceFrame.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            applyFrameWithoutActions(sourceFrame.insetBy(dx: -borderWidth, dy: -borderWidth))
            isPresenting = true
        }
        videoContainer.addSubview(view)
        view.autoresizingMask = [.width, .height]
        layoutContent()
        NSApp.addWindowsItem(self, title: title, filename: false)
        orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            guard let self, video != nil else { return }
            let finish: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                isPresenting = false
                // WebKit acknowledges the first container resize after entry; report settled bounds.
                refreshVideoSurface()
                setPointerInside(frame.contains(NSEvent.mouseLocation))
            }
            if isPresenting {
                animateFrame(to: destination, duration: Self.flyDuration, completion: finish)
            } else {
                finish()
            }
        }
    }

    func dismiss() {
        cancelFrameAnimation()
        NSApp.removeWindowsItem(self)
        orderOut(nil)
        video?.removeFromSuperview()
        video = nil
    }

    func refreshVideoSurface() {
        guard !refreshPending, video != nil else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            refreshPending = false
            guard let video, video.window === self else { return }
            Self.withoutActions {
                layoutContent()
                videoContainer.layoutSubtreeIfNeeded()
                video.setFrameSize(videoContainer.bounds.size)
                video.resize(withOldSuperviewSize: videoContainer.bounds.size)
                video.layer?.setNeedsLayout()
                video.layer?.layoutIfNeeded()
                video.needsDisplay = true
            }
        }
    }

    func setSourceSpace(_ space: SpaceModel?) { backdrop.rootView = Color.black }

    private func observeAppearance() {
        let appearance = withObservationTracking {
            BrowserDeviceAppearanceStore.shared.pictureInPictureAppearance
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAppearance() }
        }
        guard appearance != frameAppearance else { return }
        let change = (appearance.borderWidth - borderWidth) * 2
        frameAppearance = appearance
        if change != 0 { reconcileDestination(widthDelta: change) }
        layoutContent()
        invalidateShadow()
        if change != 0 { refreshVideoSurface() }
    }

    private func layoutContent() {
        Self.withoutActions {
            let bounds = surface.bounds
            surface.layer?.cornerRadius = frameAppearance.cornerRadius
            backdrop.isHidden = borderWidth <= 0
            if !backdrop.isHidden, backdrop.frame != bounds { backdrop.frame = bounds }
            let insetVideo = bounds.insetBy(dx: borderWidth, dy: borderWidth)
            let videoFrame = insetVideo.isNull ? .zero : insetVideo
            if videoContainer.frame != videoFrame { videoContainer.frame = videoFrame }
            videoContainer.layer?.cornerRadius = frameAppearance.videoCornerRadius
            if let video, video.superview === videoContainer, video.frame != videoContainer.bounds {
                video.frame = videoContainer.bounds
            }
            layoutControls(in: bounds.insetBy(dx: Self.controlInset + borderWidth, dy: Self.controlInset + borderWidth))
        }
    }

    func setVideoSize(_ size: CGSize) {
        let next = Self.aspect(of: size)
        guard next != aspect else { return }
        aspect = next
        guard drag == nil else {
            pendingAspectReconcile = true
            return
        }
        pendingAspectReconcile = false
        reconcileDestination()
    }

    private func reconcileDestination(widthDelta: CGFloat = 0) {
        guard let visible = screen?.visibleFrame else { return }
        let previous = restingFrame
        let anchor = Self.nearestEdgeAnchor(of: previous, in: visible)
        destination = resized(
            previous, to: previous.width + widthDelta, in: visible,
            horizontal: anchor.horizontal, vertical: anchor.vertical)
        if let active = frameAnimation {
            let remaining = max(0.08, active.duration - (CACurrentMediaTime() - active.startTime))
            frameAnimation = FrameAnimation(
                from: frame, to: destination, startTime: CACurrentMediaTime(),
                duration: remaining, completion: active.completion)
        } else if !isPresenting {
            applyFrameWithoutActions(destination)
        }
    }

    private var controlActions: BrowserPictureInPictureControls.Actions {
        BrowserPictureInPictureControls.Actions(
            playPause: { [weak self] in
                guard let self else { return }
                onPlayback(!playback.isPlaying)
            },
            skip: { [weak self] interval in
                guard let self else { return }
                playback.moved(to: playback.elapsed(at: Date()) + interval)
                onSkip(interval)
            },
            seek: { [weak self] time in
                guard let self else { return }
                let interval = playback.interval(to: time)
                playback.moved(to: time)
                onSkip(interval)
            },
            restore: { [weak self] in self?.onRestore() },
            close: { [weak self] in self?.onClose() })
    }

    /// Lays out top, playback, and timeline controls inside `area`, dropping timeline then top if tight.
    private func layoutControls(in area: CGRect) {
        guard let top, let transport, let timeline else { return }
        // Insetting an undersized panel can yield CGRect.null; never pass infinite origins to hosting views.
        guard !area.isEmpty else {
            for control in controls { control.isHidden = true }
            return
        }
        func place(_ control: NSView, in rect: CGRect, visible: Bool = true) {
            control.isHidden = !visible
            let f = rect.integral
            guard visible, f.minX.isFinite, f.minY.isFinite, f.width.isFinite, f.height.isFinite else { return }
            if control.frame != f { control.frame = f }
        }
        let (upper, middle) = (top.fittingSize, transport.fittingSize)
        let lowerH = BrowserPictureInPictureControls.Timeline.height
        var showsTop = upper.width <= area.width
        var showsTimeline = BrowserPictureInPictureControls.Timeline.shows(playback)
        func room() -> (low: CGFloat, high: CGFloat) {
            let low = area.minY + (showsTimeline ? lowerH + Self.controlGap : 0)
            let high = area.maxY - (showsTop ? upper.height + Self.controlGap : 0) - middle.height
            return (low, high)
        }
        if room().low > room().high { showsTimeline = false }
        if room().low > room().high { showsTop = false }
        let (low, high) = room()
        let centred = area.midY - middle.height / 2
        let y = low <= high ? min(max(centred, low), high) : centred
        place(transport, in: CGRect(x: area.midX - middle.width / 2, y: y, width: middle.width, height: middle.height))
        let topOrigin = CGPoint(x: area.midX - upper.width / 2, y: area.maxY - upper.height)
        place(top, in: CGRect(origin: topOrigin, size: upper), visible: showsTop)
        let timelineRect = CGRect(x: area.minX, y: area.minY, width: area.width, height: lowerH)
        place(timeline, in: timelineRect, visible: showsTimeline)
    }

    private func observePlayback() {
        withObservationTracking {
            _ = BrowserPictureInPictureControls.Timeline.shows(playback)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.layoutContent()
                self?.observePlayback()
            }
        }
    }

    override func becomeKey() {
        super.becomeKey()
        updateControlVisibility()
        recalculateKeyViewLoop()
    }
    override func resignKey() {
        super.resignKey()
        updateControlVisibility()
    }
    private func setPointerInside(_ inside: Bool) {
        pointerIsInside = inside
        updateControlVisibility()
    }

    private func updateControlVisibility(animated: Bool = true) {
        let shouldShow = drag?.resizes != true && (pointerIsInside || isKeyWindow)
        guard shouldShow != controlsVisible else { return }
        controlsVisible = shouldShow
        let targetAlpha: CGFloat = shouldShow ? 1 : 0
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.controlsFadeDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                for control in controls { control.animator().alphaValue = targetAlpha }
            }
        } else {
            for control in controls { control.alphaValue = targetAlpha }
        }
    }

    // MARK: - Actions - Frame Animation

    private static func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private func applyFrameWithoutActions(_ rect: CGRect) {
        Self.withoutActions {
            setFrame(rect, display: true)
            layoutContent()
        }
    }

    private func animateFrame(
        to target: CGRect, duration: CFTimeInterval, completion: @escaping @MainActor () -> Void = {}
    ) {
        cancelFrameAnimation()
        destination = target
        let start = frame
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || duration <= 0
            || Self.framesNearlyEqual(start, target)
        {
            applyFrameWithoutActions(target)
            completion()
            return
        }
        frameAnimation = FrameAnimation(
            from: start, to: target, startTime: CACurrentMediaTime(), duration: duration, completion: completion)
        let link = displayLink(target: DisplayLinkTarget(window: self), selector: #selector(DisplayLinkTarget.step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stepFrameAnimation(_ link: CADisplayLink) {
        guard let animation = frameAnimation else { return cancelFrameAnimation() }
        let progress = min(max((CACurrentMediaTime() - animation.startTime) / animation.duration, 0), 1)
        // Ease-out quartic curve: snappy start, smooth deceleration, no overshoot past display edges.
        let eased = 1 - pow(1 - progress, 4)
        let from = animation.from
        let to = animation.to
        applyFrameWithoutActions(
            CGRect(
                x: from.minX + (to.minX - from.minX) * eased, y: from.minY + (to.minY - from.minY) * eased,
                width: from.width + (to.width - from.width) * eased,
                height: from.height + (to.height - from.height) * eased))
        if progress >= 1 {
            let completion = animation.completion
            cancelFrameAnimation()
            completion()
        }
    }

    private func cancelFrameAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        frameAnimation = nil
        isPresenting = false
    }

    // MARK: - Actions - Pointer

    private func isResizePoint(_ point: CGPoint) -> Bool {
        let edges = resizeEdges(at: point)
        return edges.horizontal != 0 || edges.vertical != 0
    }
    private func resizeEdges(at point: CGPoint) -> (horizontal: CGFloat, vertical: CGFloat) {
        let margin = max(Self.resizeMargin, borderWidth)
        let h: CGFloat = point.x <= margin ? -1 : point.x >= surface.bounds.width - margin ? 1 : 0
        let v: CGFloat = point.y <= margin ? -1 : point.y >= surface.bounds.height - margin ? 1 : 0
        return (h, v)
    }
    private func resizeCursor(at point: CGPoint) -> NSCursor {
        let position: NSCursor.FrameResizePosition
        switch resizeEdges(at: point) {
        case (-1, -1): position = .bottomLeft
        case (-1, 1): position = .topLeft
        case (1, -1): position = .bottomRight
        case (1, 1): position = .topRight
        case (-1, _): position = .left
        case (1, _): position = .right
        case (_, -1): position = .bottom
        case (_, 1): position = .top
        default: return .arrow
        }
        return .frameResize(position: position, directions: .all)
    }

    private func beginDrag(with event: NSEvent) {
        cancelFrameAnimation()
        let edges = resizeEdges(at: surface.convert(event.locationInWindow, from: nil))
        let start = pointerSample(for: event)
        let visibleFrame =
            screen?.visibleFrame ?? Self.screen(containing: start.location)?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? frame
        drag = Drag(
            original: frame, visibleFrame: visibleFrame, start: start.location,
            horizontalEdge: edges.horizontal, verticalEdge: edges.vertical, samples: [start])
        if edges.horizontal != 0 || edges.vertical != 0 { updateControlVisibility() }
    }

    private func pointerSample(for event: NSEvent) -> PointerSample {
        // Use unflipped CG location because the window may have moved before a queued drag arrives.
        let location = event.cgEvent?.unflippedLocation ?? convertPoint(toScreen: event.locationInWindow)
        return PointerSample(location: location, time: event.timestamp)
    }

    private func moveDrag(with event: NSEvent) {
        guard var drag else { return }
        let sample = pointerSample(for: event)
        drag.record(sample)
        let dx = sample.location.x - drag.start.x
        let dy = sample.location.y - drag.start.y
        if drag.resizes {
            drag.didResize = true
            let delta = Self.resizeWidthDelta(
                dx: dx, dy: dy, horizontalEdge: drag.horizontalEdge, verticalEdge: drag.verticalEdge, aspect: aspect)
            let rect = resized(
                drag.original, to: drag.original.width + delta, in: drag.visibleFrame,
                horizontal: drag.horizontalEdge, vertical: drag.verticalEdge)
            if rect != frame { applyFrameWithoutActions(rect) }
        } else {
            setFrameOrigin(CGPoint(x: drag.original.minX + dx, y: drag.original.minY + dy))
        }
        self.drag = drag
    }

    private func endDrag(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        let sample = pointerSample(for: event)
        let mouse = sample.location
        defer {
            let local = surface.convert(convertPoint(fromScreen: mouse), from: nil)
            (frame.contains(mouse) ? resizeCursor(at: local) : .arrow).set()
            updateControlVisibility()
        }
        if drag.resizes {
            if pendingAspectReconcile || !drag.didResize {
                pendingAspectReconcile = false
                let reconciled = resized(
                    frame, to: frame.width, in: drag.visibleFrame,
                    horizontal: drag.horizontalEdge, vertical: drag.verticalEdge)
                destination = reconciled
                if reconciled != frame { applyFrameWithoutActions(reconciled) }
            } else {
                destination = frame
            }
            return refreshVideoSurface()
        }
        pendingAspectReconcile = false
        guard let visible = (Self.screen(containing: mouse) ?? screen)?.visibleFrame else { return }
        let dropped = drag.original.offsetBy(dx: mouse.x - drag.start.x, dy: mouse.y - drag.start.y)
        let settleBounds =
            (visible.width > dropped.width + Self.inset * 2 && visible.height > dropped.height + Self.inset * 2)
            ? visible.insetBy(dx: Self.inset, dy: Self.inset) : visible
        let settled = resized(dropped, to: dropped.width, in: settleBounds)
        guard let velocity = drag.flick(at: sample) else {
            if Self.framesNearlyEqual(frame, settled) {
                destination = settled
                if frame != settled { applyFrameWithoutActions(settled) }
                refreshVideoSurface()
            } else {
                animateFrame(to: settled, duration: Self.settleDuration) { [weak self] in self?.refreshVideoSurface() }
            }
            return
        }
        let horiz = abs(velocity.dx) >= abs(velocity.dy) * 0.25 ? velocity.dx > 0 : settled.midX > visible.midX
        let vert = abs(velocity.dy) >= abs(velocity.dx) * 0.25 ? velocity.dy > 0 : settled.midY > visible.midY
        let x = horiz ? visible.maxX - settled.width - Self.inset : visible.minX + Self.inset
        let y = vert ? visible.maxY - settled.height - Self.inset : visible.minY + Self.inset
        let target = Self.contained(CGRect(origin: CGPoint(x: x, y: y), size: settled.size), in: visible)
        animateFrame(to: target, duration: Self.flyDuration) { [weak self] in self?.refreshVideoSurface() }
    }

    // MARK: - Actions - Geometry

    private func resized(
        _ rect: CGRect, to width: CGFloat, in bounds: CGRect, horizontal: CGFloat = 0, vertical: CGFloat = 0
    ) -> CGRect {
        Self.resized(
            rect, to: width, in: bounds, horizontal: horizontal, vertical: vertical,
            borderWidth: borderWidth, aspect: aspect, backingScale: backingScaleFactor)
    }

    /// Projects a pointer delta onto the dragged edge or corner's aspect-locked ray.
    static func resizeWidthDelta(
        dx: CGFloat, dy: CGFloat, horizontalEdge: CGFloat, verticalEdge: CGFloat, aspect: CGFloat
    ) -> CGFloat {
        if verticalEdge == 0 { return dx * horizontalEdge }
        if horizontalEdge == 0 { return dy * verticalEdge * aspect }
        let aspectSquared = aspect * aspect
        return (aspectSquared * dx * horizontalEdge + dy * verticalEdge * aspect) / (aspectSquared + 1)
    }

    /// Resizes `frame` to `width` preserving aspect ratio and pinning any anchored edge inside `bounds`.
    static func resized(
        _ frame: CGRect, to width: CGFloat, in bounds: CGRect,
        horizontal: CGFloat = 0, vertical: CGFloat = 0,
        borderWidth: CGFloat, aspect: CGFloat, backingScale: CGFloat = 1
    ) -> CGRect {
        func available(_ edge: CGFloat, _ lo: CGFloat, _ hi: CGFloat, _ bLo: CGFloat, _ bHi: CGFloat) -> CGFloat {
            if edge < 0 { return min(bHi - bLo, max(0, min(hi, bHi) - bLo)) }
            if edge > 0 { return min(bHi - bLo, max(0, bHi - max(lo, bLo))) }
            return bHi - bLo
        }
        func origin(_ edge: CGFloat, _ lo: CGFloat, _ hi: CGFloat, _ len: CGFloat, _ scale: CGFloat) -> CGFloat {
            edge < 0 ? hi - len : edge > 0 ? lo : round(((lo + hi) / 2 - len / 2) * scale) / scale
        }
        let scale = max(1, backingScale)
        let border = borderWidth * 2
        let availW = available(horizontal, frame.minX, frame.maxX, bounds.minX, bounds.maxX)
        let availH = available(vertical, frame.minY, frame.maxY, bounds.minY, bounds.maxY)
        let maxW = max(
            border + 1,
            min(
                min(bounds.width, (bounds.height - border) * aspect + border),
                min(availW, (availH - border) * aspect + border)))
        let minW = min(Self.minimumWidth, maxW)
        let alignedMax = max(minW, floor(maxW * scale) / scale)
        let alignedMin = min(alignedMax, ceil(minW * scale) / scale)
        let clamped = min(max(alignedMin, width), alignedMax)
        let w = min(max(alignedMin, round(clamped * scale) / scale), alignedMax)
        let h = min(availH, max(1, floor(((w - border) / aspect + border) * scale + 0.5) / scale))
        return Self.contained(
            CGRect(
                x: origin(horizontal, frame.minX, frame.maxX, w, scale),
                y: origin(vertical, frame.minY, frame.maxY, h, scale),
                width: w, height: h),
            in: bounds)
    }

    private static func nearestEdgeAnchor(of frame: CGRect, in bounds: CGRect) -> (
        horizontal: CGFloat, vertical: CGFloat
    ) {
        let threshold = Self.inset * 2
        func axis(_ lo: CGFloat, _ hi: CGFloat, _ bLo: CGFloat, _ bHi: CGFloat) -> CGFloat {
            abs(bHi - hi) <= threshold ? -1 : abs(lo - bLo) <= threshold ? 1 : 0
        }
        return (
            axis(frame.minX, frame.maxX, bounds.minX, bounds.maxX),
            axis(frame.minY, frame.maxY, bounds.minY, bounds.maxY)
        )
    }

    private static func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }
    private static func framesNearlyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
            && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }
    static func contained(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        CGRect(
            x: max(bounds.minX, min(rect.minX, bounds.maxX - rect.width)),
            y: max(bounds.minY, min(rect.minY, bounds.maxY - rect.height)),
            width: rect.width, height: rect.height)
    }
    private static func aspect(of size: CGSize) -> CGFloat {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return 16.0 / 9.0 }
        return size.width / size.height
    }
}
