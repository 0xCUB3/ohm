import AppKit
import os

struct BrowserWebFocusRestorationGate: Equatable {
    let browserChromeOwnsFocus: Bool
    let pageChromeOwnsFocus: Bool

    static let suppressed = BrowserWebFocusRestorationGate(browserChromeOwnsFocus: true, pageChromeOwnsFocus: false)
    var allowsWebPageFocus: Bool { !browserChromeOwnsFocus && !pageChromeOwnsFocus }
    func allowsRestoration(
        hasPendingCandidate: Bool, candidateBelongsToWebView: Bool, windowIsKey: Bool, applicationIsActive: Bool,
        windowHasAttachedSheet: Bool, menuIsTracking: Bool, accessibilityOwnsFocus: Bool,
        currentOwner: BrowserWebFocusRestorationCurrentOwner
    ) -> Bool {
        hasPendingCandidate && candidateBelongsToWebView && allowsWebPageFocus && windowIsKey && applicationIsActive
            && !windowHasAttachedSheet && !menuIsTracking && !accessibilityOwnsFocus && currentOwner != .other
    }

    /// Whether the page may claim an unheld keyboard in its window. Unlike
    /// restoration, nothing is taken from assistive technologies.
    func allowsTakingUnheldKeyboard(
        windowIsKey: Bool, applicationIsActive: Bool, windowHasAttachedSheet: Bool, menuIsTracking: Bool
    ) -> Bool {
        allowsWebPageFocus && windowIsKey && applicationIsActive && !windowHasAttachedSheet && !menuIsTracking
    }
}

enum BrowserWebFocusRestorationCurrentOwner: Equatable {
    case neutral
    case webContent
    case departingWebContent
    case other
}

@MainActor
final class BrowserMenuTrackingMonitor {
    static let shared = BrowserMenuTrackingMonitor()
    private static let transitions: [(Notification.Name, Int)] = [
        (NSMenu.didBeginTrackingNotification, 1),
        (NSMenu.didEndTrackingNotification, -1),
    ]

    private var observationTokens: [NSObjectProtocol] = []
    private var trackingDepth = 0
    var isTracking: Bool { trackingDepth > 0 }

    init(notificationCenter: NotificationCenter = .default) {
        observationTokens = Self.transitions.map { name, delta in
            notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.trackingDepth = max(0, self.trackingDepth + delta)
                }
            }
        }
    }
}

/// Remembers the engine's AppKit responder (never a DOM node) so focus returns
/// after the resident view moves between SwiftUI hosts.
@MainActor
final class BrowserWebFocusRestorationController {
    private weak var webView: NSView?
    private weak var candidate: NSView?
    private weak var permittedOutgoingWebView: NSView?
    private(set) var hasPendingRestoration = false
    private var presentationFocusProtectionGeneration = 0
    private(set) var allowsNativeFocusAcquisition = true

    init(webView: NSView) { self.webView = webView }
    func remember(_ responder: NSView) {
        guard let webView, Self.isView(responder, containedIn: webView) else { return }
        candidate = responder
    }
    func captureBeforeDeparture() {
        guard let webView, let window = webView.window else { return invalidate() }
        if let responder = window.firstResponder as? NSView, Self.isView(responder, containedIn: webView) {
            remember(responder)
            hasPendingRestoration = false
            return
        }
        let isNeutral = window.firstResponder == nil || window.firstResponder === window
        if !(isNeutral && validCandidate() != nil) { invalidate() }
    }
    /// Adopts the responder already inside the web view so an older candidate
    /// cannot steal focus from it.
    func adoptCurrentFocus() -> Bool {
        guard let webView, let responder = webView.window?.firstResponder as? NSView,
            Self.isView(responder, containedIn: webView)
        else { return false }
        candidate = responder
        clearPending()
        return true
    }
    /// Requests focus for the page once chrome lets go, optionally displacing
    /// an outgoing page such as a closing Peek.
    func requestPageFocus(displacing outgoingWebView: NSView? = nil) {
        guard let webView, !adoptCurrentFocus() else { return }
        if validCandidate() == nil { candidate = webView }
        permittedOutgoingWebView = outgoingWebView
        hasPendingRestoration = true
    }
    func requestRestoration(displacing outgoingWebView: NSView? = nil) {
        guard validCandidate() != nil else { return clearPending() }
        permittedOutgoingWebView = outgoingWebView
        hasPendingRestoration = true
    }
    func invalidate() {
        candidate = nil
        clearPending()
    }
    private func clearPending() {
        permittedOutgoingWebView = nil
        hasPendingRestoration = false
    }
    func beginPresentationFocusProtection() -> Int {
        // Suppress SwiftUI replaying prior focus while mounting an active tab under chrome focus.
        presentationFocusProtectionGeneration &+= 1
        allowsNativeFocusAcquisition = false
        return presentationFocusProtectionGeneration
    }
    func endPresentationFocusProtection(generation: Int) {
        guard generation == presentationFocusProtectionGeneration else { return }
        allowsNativeFocusAcquisition = true
    }

    @discardableResult
    func restoreIfNeeded(
        in host: NSView, gate: BrowserWebFocusRestorationGate, applicationIsActive: Bool = NSApp.isActive,
        accessibilityOwnsFocus: Bool = NSWorkspace.shared.isVoiceOverEnabled || NSApp.isFullKeyboardAccessEnabled,
        menuIsTracking: Bool = BrowserMenuTrackingMonitor.shared.isTracking, windowIsKey: Bool? = nil
    ) -> Bool {
        guard hasPendingRestoration, webView != nil, let window = host.window else { return false }
        guard let candidate = validCandidate() else {
            invalidate()
            return false
        }
        // Defer while the live engine view finishes moving into its new host window.
        guard let candidateWindow = candidate.window else { return false }
        guard candidateWindow === window,
            gate.allowsRestoration(
                hasPendingCandidate: true, candidateBelongsToWebView: true,
                windowIsKey: windowIsKey ?? window.isKeyWindow, applicationIsActive: applicationIsActive,
                windowHasAttachedSheet: window.attachedSheet != nil, menuIsTracking: menuIsTracking,
                accessibilityOwnsFocus: accessibilityOwnsFocus,
                currentOwner: currentOwner(window.firstResponder, candidate: candidate, host: host))
        else {
            invalidate()
            return false
        }
        clearPending()
        guard window.makeFirstResponder(candidate) else {
            invalidate()
            return false
        }
        return true
    }

    @discardableResult
    func takeUnheldKeyboard(
        in host: NSView, gate: BrowserWebFocusRestorationGate, applicationIsActive: Bool = NSApp.isActive,
        menuIsTracking: Bool = BrowserMenuTrackingMonitor.shared.isTracking, windowIsKey: Bool? = nil
    ) -> Bool {
        guard !hasPendingRestoration, let webView, let window = host.window, webView.window === window,
            currentOwner(window.firstResponder, candidate: nil, host: host) == .neutral,
            gate.allowsTakingUnheldKeyboard(
                windowIsKey: windowIsKey ?? window.isKeyWindow, applicationIsActive: applicationIsActive,
                windowHasAttachedSheet: window.attachedSheet != nil, menuIsTracking: menuIsTracking)
        else { return false }
        return window.makeFirstResponder(validCandidate() ?? webView)
    }

    private func validCandidate() -> NSView? {
        guard let webView, let candidate, Self.isView(candidate, containedIn: webView) else { return nil }
        return candidate
    }
    private func currentOwner(
        _ responder: NSResponder?, candidate: NSView?, host: NSView
    ) -> BrowserWebFocusRestorationCurrentOwner {
        if responder == nil || responder === host.window || responder === host { return .neutral }
        if let candidate, responder === candidate { return .webContent }
        guard let view = responder as? NSView else { return .other }
        if let webView, Self.isView(view, containedIn: webView) { return .webContent }
        if let permittedOutgoingWebView, Self.isView(view, containedIn: permittedOutgoingWebView) {
            return .departingWebContent
        }
        return .other
    }
    fileprivate static func isView(_ view: NSView, containedIn ancestor: NSView) -> Bool {
        view === ancestor || view.isDescendant(of: ancestor)
    }
}

/// How a window shows the page in one of its hosts.
enum BrowserPagePresentation {
    case hidden
    case presented
}

/// Optional engine hooks. The host owns AppKit attachment and focus.
@MainActor
protocol BrowserNativePageSurfaceLifecycle: AnyObject {
    func didAttach(to host: BrowserWebHostView)
    func willDetach(from host: BrowserWebHostView)
    func presentationDidChange(in host: BrowserWebHostView)
    var holdsReplacedPageUntilDrawn: Bool { get }
    /// Whether this surface already has painted content and can replace an outgoing page immediately.
    var hasPaintedContent: Bool { get }
    var shouldKeepInWindowOnDismantle: Bool { get }
}

extension BrowserNativePageSurfaceLifecycle {
    func presentationDidChange(in host: BrowserWebHostView) {}
    var holdsReplacedPageUntilDrawn: Bool { false }
    var hasPaintedContent: Bool { true }
    var shouldKeepInWindowOnDismantle: Bool { true }
}

/// Shows an engine-owned page view inside the newest drawn SwiftUI host
/// claiming it in the same window. Moves within one window never detach the
/// view from the window, avoiding blank frames and lost focus; dismantled
/// hosts briefly park the view hidden in the window for their replacement.
@MainActor
final class BrowserWebHostView: NSView {
    // MARK: - Static Variables

    private static let lifecycleSignposter = DiagnosticLog.surfaceLifecycle.signposter
    private static let claimants = NSHashTable<BrowserWebHostView>.weakObjects()
    private static var claimCount = 0
    /// Bounded fallback frames to hold a replaced page above an unpainted replacement (~17 ms at 120 Hz).
    private static let replacementHoldFrames = 2
    private static let keptWebViews = NSMapTable<NSView, NSNumber>.weakToStrongObjects()
    private static var keepCount = 0
    private static let keptWebViewWait = Duration.milliseconds(150)
    private static let layoutHold = Duration.milliseconds(500)
    private static let pictureFade: TimeInterval = 0.22
    private static let windowNotificationNames: [Notification.Name] = [
        NSWindow.didBecomeKeyNotification,
        NSWindow.didEndSheetNotification,
        NSMenu.didEndTrackingNotification,
    ]

    // MARK: - Variables

    private weak var hostedWebView: NSView?
    private(set) weak var focusRestoration: BrowserWebFocusRestorationController?
    private weak var lastWindow: NSWindow?
    private lazy var titleBarTracker = BrowserTitleBarPointerTracker(view: self, region: .page)
    private var titleBarTrackingArea: NSTrackingArea?
    private var focusRestorationGate = BrowserWebFocusRestorationGate.suppressed
    private var isPageActive = false
    private(set) var presentation = BrowserPagePresentation.presented
    private var focusRestorationAttemptGeneration = 0
    private var takesUnheldKeyboard = false
    private var firstResponderObservation: NSKeyValueObservation?
    private var claim = 0
    private var awaitsWindow = false
    private var replacedWebView: NSView?
    private var replacedFramesLeft = 0
    private var replacedDisplayLink: CADisplayLink?
    var hasActiveReplacementDisplayLink: Bool { replacedDisplayLink != nil }
    private var cover: BrowserPageEngineCover?
    private var pageHold: PageHold?

    // MARK: - Actions - Hosting

    func attach(
        _ webView: NSView, focusRestoration: BrowserWebFocusRestorationController? = nil, allowsAttachment: Bool = true
    ) {
        guard allowsAttachment else { return detach() }
        if hostedWebView === webView {
            if awaitsWindow || webView.superview === self {
                self.focusRestoration = focusRestoration
                return
            }
            if webView.superview != nil {
                // Keep the stale claim so repeated updates cannot steal ownership back.
                self.focusRestoration = nil
                isPageActive = false
                Self.showWhereDrawn(webView)
                return
            }
        }

        dropHold()
        let attachInterval = Self.lifecycleSignposter.beginInterval("Attach Page View")
        defer { Self.lifecycleSignposter.endInterval("Attach Page View", attachInterval) }

        let detachInterval = Self.lifecycleSignposter.beginInterval("Detach Previous Page View")
        let replaced = replaceableWebView(for: webView)
        if replaced != nil {
            resetClaimState()
        } else {
            detach()
        }
        Self.lifecycleSignposter.endInterval("Detach Previous Page View", detachInterval)

        Self.claimCount &+= 1
        claim = Self.claimCount
        hostedWebView = webView
        Self.claimants.add(self)
        guard window != nil || webView.window == nil else {
            awaitsWindow = true
            self.focusRestoration = focusRestoration
            return
        }
        show(webView, focusRestoration: focusRestoration, below: replaced)
        if let replaced { holdUntilReplacementDraws(replaced) }
    }

    func detach() { detach(keepingInWindow: false) }

    /// SwiftUI took this host down; keep a presented view hidden in the window
    /// briefly for the replacement host SwiftUI mounts next.
    func dismantle() { detach(keepingInWindow: true) }

    private func detach(keepingInWindow: Bool) {
        dropHold()
        releaseReplacedWebView()
        guard let hostedWebView else {
            awaitsWindow = false
            return
        }
        let showsHostedWebView = hostedWebView.superview === self
        let focusRestoration = focusRestoration
        let placement = window ?? lastWindow
        resetClaimState()
        guard showsHostedWebView else { return }
        (hostedWebView as? any BrowserNativePageSurfaceLifecycle)?.willDetach(from: self)
        let successor = Self.successor(for: hostedWebView, in: placement)
        let allowsKeep =
            (hostedWebView as? any BrowserNativePageSurfaceLifecycle)?.shouldKeepInWindowOnDismantle ?? true
        if let successor, successor.window != nil || hostedWebView.window == nil {
            successor.show(hostedWebView, focusRestoration: focusRestoration)
        } else if allowsKeep, let window = hostedWebView.window, presentation != .hidden,
            successor != nil || keepingInWindow
        {
            Self.keep(hostedWebView, in: window)
        } else {
            hostedWebView.removeFromSuperview()
        }
    }

    private func resetClaimState() {
        Self.claimants.remove(self)
        awaitsWindow = false
        hostedWebView = nil
        focusRestoration = nil
        isPageActive = false
        takesUnheldKeyboard = false
        focusRestorationAttemptGeneration &+= 1
    }
    private func isPlaced(with window: NSWindow?) -> Bool {
        guard let window, let placement = self.window ?? lastWindow else { return true }
        return placement === window
    }
    private var isDrawn: Bool { window != nil && !isHiddenOrHasHiddenAncestor }

    private static func successor(for webView: NSView, in window: NSWindow?) -> BrowserWebHostView? {
        var best: BrowserWebHostView?
        for candidate in claimants.allObjects
        where candidate.hostedWebView === webView && candidate.isPlaced(with: window) {
            if let current = best,
                (candidate.isDrawn ? 1 : 0, candidate.claim) <= (current.isDrawn ? 1 : 0, current.claim)
            {
                continue
            }
            best = candidate
        }
        return best
    }

    private static func keep(_ webView: NSView, in window: NSWindow) {
        guard let content = window.contentView, let frame = content.superview else {
            webView.removeFromSuperview()
            return
        }
        keepCount &+= 1
        let keep = keepCount
        keptWebViews.setObject(NSNumber(value: keep), forKey: webView)
        webView.alphaValue = 0
        frame.addSubview(webView, positioned: .below, relativeTo: content)
        Task { @MainActor [weak webView] in
            try? await Task.sleep(for: keptWebViewWait)
            guard let webView, keptWebViews.object(forKey: webView)?.intValue == keep else { return }
            if let host = successor(for: webView, in: webView.window), host.window != nil {
                host.show(webView, focusRestoration: nil)
                if host.isPageActive { host.scheduleFocusRestoration() }
            } else {
                keptWebViews.removeObject(forKey: webView)
                webView.removeFromSuperview()
                webView.alphaValue = 1
            }
        }
    }
    private static func showWhereDrawn(_ webView: NSView) {
        guard let showing = webView.superview as? BrowserWebHostView, !showing.isDrawn,
            let host = successor(for: webView, in: showing.window ?? showing.lastWindow), host.isDrawn
        else { return }
        let focusRestoration = showing.focusRestoration
        (webView as? any BrowserNativePageSurfaceLifecycle)?.willDetach(from: showing)
        host.show(webView, focusRestoration: focusRestoration)
        if host.isPageActive { host.scheduleFocusRestoration() }
    }

    // MARK: - Actions - Replacement

    private func replaceableWebView(for incoming: NSView) -> NSView? {
        releaseReplacedWebView()
        guard let hostedWebView, hostedWebView.superview === self, window != nil,
            (hostedWebView as? any BrowserNativePageSurfaceLifecycle)?.holdsReplacedPageUntilDrawn == true,
            (incoming as? any BrowserNativePageSurfaceLifecycle)?.hasPaintedContent != true,
            !Self.claimants.allObjects.contains(where: { $0 !== self && $0.hostedWebView === hostedWebView })
        else { return nil }
        return hostedWebView
    }

    private func holdUntilReplacementDraws(_ webView: NSView) {
        replacedWebView = webView
        replacedFramesLeft = Self.replacementHoldFrames
        let link = displayLink(target: self, selector: #selector(replacementFrameElapsed(_:)))
        link.add(to: .main, forMode: .common)
        replacedDisplayLink = link
    }
    @objc private func replacementFrameElapsed(_ link: CADisplayLink) {
        replacedFramesLeft -= 1
        if replacedFramesLeft <= 0 { releaseReplacedWebView() }
    }
    private func releaseReplacedWebView() {
        replacedDisplayLink?.invalidate()
        replacedDisplayLink = nil
        guard let replaced = replacedWebView else { return }
        replacedWebView = nil
        guard replaced.superview === self else { return }
        (replaced as? any BrowserNativePageSurfaceLifecycle)?.willDetach(from: self)
        replaced.removeFromSuperview()
    }
    func cover(with cover: BrowserPageEngineCover?) {
        guard cover !== self.cover else { return }
        if self.cover?.superview === self { self.cover?.removeFromSuperview() }
        self.cover = cover
        guard let cover else { return }
        cover.frame = bounds
        addSubview(cover)
    }

    func holdLayout(insetBy change: NSEdgeInsets, pictured page: BrowserPage) {
        let place = pageHold?.place ?? convert(bounds, to: nil)
        let start = pageHold?.end ?? place
        let end = NSRect(
            x: start.minX + change.left, y: start.minY + change.bottom,
            width: start.width - change.left - change.right, height: start.height - change.top - change.bottom)
        guard end.width > 200 else { return endHold() }
        pageHold?.steps.cancel()
        clipsToBounds = true
        let steps = Task { [weak self] in
            async let isOver: Void? = try? Task.sleep(for: Self.layoutHold)
            let picture = await page.picture()
            guard !Task.isCancelled, let self else { return }
            pageHold?.place = end
            if let picture { fade(PagePicture(of: picture, at: place), once: page) }
            layoutHostedWebView()
            await isOver
            if !Task.isCancelled { endHold() }
        }
        pageHold = PageHold(place: place, end: end, steps: steps)
    }

    private func fade(_ picture: PagePicture, once page: BrowserPage) {
        addSubview(picture, positioned: .above, relativeTo: hostedWebView)
        Task {
            await page.drawing()
            picture.fade(over: Self.pictureFade)
        }
    }
    private func endHold() {
        guard let pageHold else { return }
        pageHold.steps.cancel()
        self.pageHold = nil
        layoutHostedWebView()
        titleBarTracker.checkPointerSoon()
    }
    private func dropHold() {
        endHold()
        for case let picture as PagePicture in subviews {
            picture.layer?.contents = nil
            picture.removeFromSuperview()
        }
    }

    // MARK: - Actions - Showing

    private func show(
        _ webView: NSView, focusRestoration: BrowserWebFocusRestorationController?, below replaced: NSView? = nil
    ) {
        self.focusRestoration = focusRestoration ?? self.focusRestoration
        awaitsWindow = false

        if window == nil || webView.window !== window {
            Self.lifecycleSignposter.withIntervalSignpost("Remove Page View From Parent") {
                webView.removeFromSuperview()
            }
        }
        if Self.keptWebViews.object(forKey: webView) != nil {
            Self.keptWebViews.removeObject(forKey: webView)
            webView.alphaValue = 1
        }

        // Frame-based layout keeps WebKit's reparented inspector surfaces sized correctly.
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
        if !bounds.isEmpty { webView.frame = bounds }

        Self.lifecycleSignposter.withIntervalSignpost("Add Page View Subview") {
            let above = (replaced?.superview === self ? replaced : nil) ?? (cover?.superview === self ? cover : nil)
            if let above {
                addSubview(webView, positioned: .below, relativeTo: above)
            } else {
                addSubview(webView)
            }
        }
        takesUnheldKeyboard = true
        (webView as? any BrowserNativePageSurfaceLifecycle)?.didAttach(to: self)
    }

    var allowsPageFocus: Bool { isPageActive && focusRestorationGate.allowsWebPageFocus }

    // MARK: - Actions - Presentation

    func updatePresentation(_ presentation: BrowserPagePresentation) {
        guard presentation != self.presentation else { return }
        self.presentation = presentation
        if presentation == .hidden {
            dropHold()
            releaseReplacedWebView()
        }
        guard let hostedWebView, hostedWebView.superview === self else { return }
        (hostedWebView as? any BrowserNativePageSurfaceLifecycle)?.presentationDidChange(in: self)
        if presentation == .presented, isPageActive, takesUnheldKeyboard { scheduleFocusRestoration() }
    }

    // MARK: - Actions - Focus

    func updateFocusPresentation(isPageActive: Bool, gate: BrowserWebFocusRestorationGate) {
        guard isPageActive != self.isPageActive || gate != focusRestorationGate else { return }
        let opensToPage =
            isPageActive
            && (!self.isPageActive || (gate.allowsWebPageFocus && !focusRestorationGate.allowsWebPageFocus))
        self.isPageActive = isPageActive
        focusRestorationGate = gate
        focusRestorationAttemptGeneration &+= 1
        if !isPageActive { takesUnheldKeyboard = false }

        if isPageActive { scheduleFocusRestoration(takingUnheldKeyboard: opensToPage) }
        if !isPageActive || !gate.allowsWebPageFocus, let focusRestoration {
            let generation = focusRestoration.beginPresentationFocusProtection()
            DispatchQueue.main.async { [weak focusRestoration] in
                focusRestoration?.endPresentationFocusProtection(generation: generation)
            }
        }
    }

    private func scheduleFocusRestoration(takingUnheldKeyboard: Bool = false) {
        if takingUnheldKeyboard { takesUnheldKeyboard = true }
        focusRestorationAttemptGeneration &+= 1
        let generation = focusRestorationAttemptGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusRestorationAttemptGeneration == generation,
                self.isPageActive, self.hostedWebView?.superview === self,
                let focusRestoration = self.focusRestoration
            else { return }
            if focusRestoration.restoreIfNeeded(in: self, gate: self.focusRestorationGate) {
                self.takesUnheldKeyboard = false
            } else if self.takesUnheldKeyboard, self.presentation == .presented,
                focusRestoration.takeUnheldKeyboard(in: self, gate: self.focusRestorationGate) || self.pageHoldsKeyboard
            {
                self.takesUnheldKeyboard = false
            }
        }
    }

    private var pageHoldsKeyboard: Bool {
        guard let hostedWebView, let responder = window?.firstResponder as? NSView else { return false }
        return BrowserWebFocusRestorationController.isView(responder, containedIn: hostedWebView)
    }
    private func watchWindow() {
        stopWatchingWindow()
        guard let window else {
            firstResponderObservation = nil
            return
        }
        firstResponderObservation = window.observe(\.firstResponder) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self, self.isPageActive,
                    window.firstResponder == nil || window.firstResponder === window
                else { return }
                self.scheduleFocusRestoration(takingUnheldKeyboard: true)
            }
        }
        let center = NotificationCenter.default
        for name in Self.windowNotificationNames {
            let object: Any? = name == NSMenu.didEndTrackingNotification ? nil : window
            center.addObserver(self, selector: #selector(windowMayHandOverKeyboard), name: name, object: object)
        }
    }

    private func stopWatchingWindow() {
        let center = NotificationCenter.default
        for name in Self.windowNotificationNames { center.removeObserver(self, name: name, object: nil) }
    }
    @objc private func windowMayHandOverKeyboard(_ notification: Notification) {
        guard isPageActive, takesUnheldKeyboard else { return }
        scheduleFocusRestoration()
    }

    // MARK: - Actions - Keyboard

    static func isPageContent(_ responder: NSResponder?) -> Bool {
        var view = responder as? NSView
        while let current = view, let superview = current.superview {
            if let host = superview as? BrowserWebHostView { return host.hostedWebView === current }
            view = superview
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        guard let hostedWebView, let responder = window?.firstResponder as? NSView,
            BrowserWebFocusRestorationController.isView(responder, containedIn: hostedWebView)
        else {
            super.keyDown(with: event)
            return
        }

        // Preserve fallback responders while suppressing terminal unhandled key-down beep.
        let fallback = BrowserWebKeyboardFallback()
        var tail: NSResponder = self
        while let next = tail.nextResponder { tail = next }
        tail.nextResponder = fallback
        defer { if tail.nextResponder === fallback { tail.nextResponder = fallback.nextResponder } }
        super.keyDown(with: event)
    }

    // MARK: - Actions - Layout

    override func layout() {
        super.layout()
        layoutHostedWebView()
        if pageHold == nil { titleBarTracker.checkPointerSoon() }
    }
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        // Ignore transient empty frames from SwiftUI transitions.
        layoutHostedWebView()
    }
    private func layoutHostedWebView() {
        guard !bounds.isEmpty, let hostedWebView, hostedWebView.superview === self else { return }
        let place = pixelAligned(pageHold.map { convert($0.place, from: nil) } ?? bounds)
        if hostedWebView.frame != place { hostedWebView.frame = place }
        for case let picture as PagePicture in subviews {
            let nextFrame = pixelAligned(convert(picture.place, from: nil))
            if picture.frame != nextFrame { picture.frame = nextFrame }
        }
    }

    private func pixelAligned(_ rect: NSRect) -> NSRect {
        guard let scale = window?.backingScaleFactor, scale > 0 else { return rect }
        let minX = (rect.minX * scale).rounded() / scale
        let minY = (rect.minY * scale).rounded() / scale
        let maxX = (rect.maxX * scale).rounded() / scale
        let maxY = (rect.maxY * scale).rounded() / scale
        return NSRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    // MARK: - Actions - Window

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            titleBarTracker.release()
            releaseReplacedWebView()
            firstResponderObservation = nil
            stopWatchingWindow()
            dropHold()
        }
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { lastWindow = window }
        if window != nil, awaitsWindow { showAwaitedWebView() }
        trackTitleBarPointer()
        watchWindow()
        if isPageActive { scheduleFocusRestoration(takingUnheldKeyboard: true) }
    }
    private func showAwaitedWebView() {
        awaitsWindow = false
        guard let hostedWebView, hostedWebView.superview !== self else { return }
        if let showing = hostedWebView.superview as? BrowserWebHostView, showing.claim > claim, showing.isDrawn {
            return
        }
        show(hostedWebView, focusRestoration: focusRestoration)
    }

    override func viewDidHide() {
        super.viewDidHide()
        titleBarTracker.release()
        if let hostedWebView { Self.showWhereDrawn(hostedWebView) }
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        titleBarTracker.checkPointerSoon()
        if let hostedWebView { Self.showWhereDrawn(hostedWebView) }
    }
    private func trackTitleBarPointer() {
        guard window != nil else { return }
        if titleBarTrackingArea == nil {
            let area = titleBarTracker.makeTrackingArea()
            addTrackingArea(area)
            titleBarTrackingArea = area
        }
        titleBarTracker.checkPointerSoon()
    }
}

private struct PageHold {
    var place: NSRect
    let end: NSRect
    let steps: Task<Void, Never>
}

private final class PagePicture: NSView {
    let place: NSRect

    init(of picture: CGImage, at place: NSRect) {
        self.place = place
        super.init(frame: .zero)
        let layer = CALayer()
        layer.contents = picture
        layer.contentsGravity = .topLeft
        layer.contentsScale = CGFloat(picture.width) / max(1, place.width)
        self.layer = layer
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func fade(over duration: TimeInterval) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        }
        layer?.opacity = 0
        layer?.add(fade, forKey: "fade")
        CATransaction.commit()
    }
}

@MainActor
private final class BrowserWebKeyboardFallback: NSResponder {
    override func noResponder(for eventSelector: Selector) {
        guard eventSelector != #selector(NSResponder.keyDown(with:)) else { return }
        super.noResponder(for: eventSelector)
    }
}
