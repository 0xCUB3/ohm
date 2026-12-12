import AppKit
import SwiftUI

/// Configures the hosting `NSWindow` for Orbit's borderless behind-window frosted
/// glass presentation and aligns the real native macOS traffic light buttons
/// dead-center at `y = 20 pt` inside the `40 pt` header band (`x = 14 pt`).
///
/// Preserves native close/minimize/zoom behavior, hover group highlight, and
/// AppKit-owned fullscreen titlebar transitions.
struct OrbitTrafficLightsHost: NSViewRepresentable {
    var alignToRightSidebar: Bool = false
    var sidebarWidth: CGFloat = OrbitTokens.sidebarWidth
    var isVisible: Bool = true
    var onFullScreenChanged: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> OrbitTrafficLightsHostView {
        OrbitTrafficLightsHostView()
    }

    func updateNSView(_ view: OrbitTrafficLightsHostView, context: Context) {
        view.onFullScreenChanged = onFullScreenChanged
        view.alignToRightSidebar = alignToRightSidebar
        view.sidebarWidth = sidebarWidth
        view.controlsVisible = isVisible
        view.applyWindowStylingAndPosition()
    }

    static func dismantleNSView(_ view: OrbitTrafficLightsHostView, coordinator: ()) {
        view.teardown()
    }
}

@MainActor
final class OrbitTrafficLightsHostView: NSView {
    private static let buttonTypes: [NSWindow.ButtonType] = [
        .closeButton,
        .miniaturizeButton,
        .zoomButton,
    ]
    /// Horizontal center-to-center spacing between 12 pt macOS traffic lights (`12 + 8 = 20 pt`).
    private static let buttonPitch: CGFloat = 20

    var alignToRightSidebar = false
    var sidebarWidth: CGFloat = OrbitTokens.sidebarWidth
    var controlsVisible = true
    var onFullScreenChanged: ((Bool) -> Void)?

    private var windowObservers: [NSObjectProtocol] = []
    private var titleObservation: NSKeyValueObservation?
    private var isPositionedOnce = false

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            stopObserving()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindow()
        applyWindowStylingAndPosition()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        positionTrafficLights()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func teardown() {
        stopObserving()
    }

    func applyWindowStylingAndPosition() {
        guard let window else { return }

        let isFullScreen = window.styleMask.contains(.fullScreen)
        onFullScreenChanged?(isFullScreen)

        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        if window.isOpaque {
            window.isOpaque = false
        }
        if window.backgroundColor != .clear {
            window.backgroundColor = .clear
        }
        if !isFullScreen {
            if window.titleVisibility != .hidden {
                window.titleVisibility = .hidden
            }
            if !window.titlebarAppearsTransparent {
                window.titlebarAppearsTransparent = true
            }
            if window.titlebarSeparatorStyle != .none {
                window.titlebarSeparatorStyle = .none
            }
            // Clear any legacy NSToolbar that would inflate the titlebar band above 40 pt.
            if window.toolbar != nil {
                window.toolbar = nil
            }
        }

        let shouldHide = !controlsVisible && !isFullScreen
        for type in Self.buttonTypes {
            guard let button = window.standardWindowButton(type) else { continue }
            if button.isHidden != shouldHide {
                button.isHidden = shouldHide
            }
        }

        positionTrafficLights()
    }

    private func positionTrafficLights() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }

        let windowHeight = window.frame.height
        let windowWidth = window.contentView?.bounds.width ?? window.frame.width
        let baseLeadingX: CGFloat = alignToRightSidebar
            ? max(OrbitTokens.trafficLightsLeadingX, windowWidth - sidebarWidth + OrbitTokens.trafficLightsLeadingX)
            : OrbitTokens.trafficLightsLeadingX

        for (index, type) in Self.buttonTypes.enumerated() {
            guard let button = window.standardWindowButton(type), let parent = button.superview else { continue }

            let targetWindowX = baseLeadingX + CGFloat(index) * Self.buttonPitch
            let buttonHeight = button.frame.height > 0 ? button.frame.height : 14
            // Window coordinates have origin at bottom-left, so y = windowHeight - 20 is 20 pt below window top.
            let targetWindowMinY = windowHeight - OrbitTokens.trafficLightsCenterY - (buttonHeight / 2)

            let converted = parent.convert(NSPoint(x: targetWindowX, y: targetWindowMinY), from: nil)
            // Keep inside parent bounds so AppKit never clips the bottom edge of a 28 pt titlebar container.
            let clampedY: CGFloat
            if parent.isFlipped {
                let flippedTarget = OrbitTokens.trafficLightsCenterY - (buttonHeight / 2)
                clampedY = max(0, min(flippedTarget, max(0, parent.bounds.height - buttonHeight)))
            } else {
                clampedY = max(0, min(converted.y, max(0, parent.bounds.height - buttonHeight)))
            }

            let targetOrigin = NSPoint(x: converted.x, y: clampedY)
            if abs(button.frame.origin.x - targetOrigin.x) > 0.5
                || abs(button.frame.origin.y - targetOrigin.y) > 0.5
                || !isPositionedOnce
            {
                button.setFrameOrigin(targetOrigin)
            }
        }
        isPositionedOnce = true
    }

    private func observeWindow() {
        stopObserving()
        guard let window else { return }

        let notifications: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didResizeNotification,
            NSWindow.didUpdateNotification,
            NSWindow.willEnterFullScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
        ]

        windowObservers = notifications.map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWindowNotification(name)
                }
            }
        }

        titleObservation = window.observe(\.title) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.positionTrafficLights()
            }
        }

        for type in Self.buttonTypes {
            guard let button = window.standardWindowButton(type) else { continue }
            button.postsFrameChangedNotifications = true
            windowObservers.append(
                NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification,
                    object: button,
                    queue: .main
                ) { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in
                        self?.positionTrafficLights()
                    }
                }
            )
        }
    }

    private func handleWindowNotification(_ name: Notification.Name) {
        switch name {
        case NSWindow.didUpdateNotification, NSWindow.didResizeNotification:
            positionTrafficLights()
        case NSWindow.willEnterFullScreenNotification:
            onFullScreenChanged?(true)
        case NSWindow.didEnterFullScreenNotification:
            onFullScreenChanged?(true)
        case NSWindow.willExitFullScreenNotification, NSWindow.didExitFullScreenNotification:
            onFullScreenChanged?(false)
            DispatchQueue.main.async { [weak self] in
                self?.applyWindowStylingAndPosition()
            }
        default:
            DispatchQueue.main.async { [weak self] in
                self?.applyWindowStylingAndPosition()
            }
        }
    }

    private func stopObserving() {
        titleObservation?.invalidate()
        titleObservation = nil
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
    }
}
