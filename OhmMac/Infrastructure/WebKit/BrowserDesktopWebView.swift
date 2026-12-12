import AppKit
import Darwin
import WebKit

@MainActor
final class BrowserDesktopWebView: WKWebView {
    // MARK: - Types

    private typealias WebKitPageReference = @convention(c) (WKWebView, Selector) -> OpaquePointer?
    private typealias ReadRubberBanding = @convention(c) (OpaquePointer) -> Bool
    private typealias SetRubberBanding = @convention(c) (OpaquePointer, Bool) -> Void

    private struct RubberBandEdge {
        let read: ReadRubberBanding
        let set: SetRubberBanding
    }

    private final class BackSwipeIndicator: NSImageView {
        init() {
            super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
            image = NSImage(systemSymbolName: "chevron.backward.circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [.labelColor, .controlBackgroundColor]))
            imageScaling = .scaleProportionallyUpOrDown
            setAccessibilityElement(false)
            alphaValue = 0
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(progress: CGFloat, atEdgeOf page: NSRect, direction: CGFloat) {
            let travel = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 32 * progress
            let inset = 12 + travel
            let x = direction > 0 ? page.minX + inset : page.maxX - frame.width - inset
            setFrameOrigin(NSPoint(x: x, y: page.midY - frame.height / 2))
            alphaValue = min(1, progress * 4)
        }
    }

    // MARK: - Static Variables

    private static let pageReferenceSelector = NSSelectorFromString("_pageRefForTransitionToWKWebView")
    private static let leftRubberBandEdge = rubberBandEdge(
        getter: "WKPageRubberBandsAtLeft", setter: "WKPageSetRubberBandsAtLeft")
    private static let rightRubberBandEdge = rubberBandEdge(
        getter: "WKPageRubberBandsAtRight", setter: "WKPageSetRubberBandsAtRight")

    // MARK: - Variables

    /// The page that owns this view. Weak because the page owns it.
    weak var menuHost: BrowserPage?
    /// The page-owned record of this view's public AppKit editing responder.
    weak var focusRestoration: BrowserWebFocusRestorationController?
    weak var linkHover: BrowserLinkHoverController?
    weak var linkDrag: BrowserLinkDragController?
    private var wheelGestureStart: TimeInterval?
    private var backSwipeIndicator: BackSwipeIndicator?
    private var restoreBackSwipeEdge: (() -> Void)?

    private var webKitPageReference: OpaquePointer? {
        let selector = Self.pageReferenceSelector
        guard responds(to: selector) else { return nil }
        let getter = unsafeBitCast(method(for: selector), to: WebKitPageReference.self)
        return getter(self, selector)
    }

    // MARK: - Actions - Presentation and input

    override func mouseDown(with event: NSEvent) {
        linkDrag?.mouseDown(event)
        super.mouseDown(with: event)
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if superview !== newSuperview {
            linkHover?.detach()
            linkDrag?.detach()
            cancelBackSwipe()
        }
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            linkHover?.invalidate()
            linkDrag?.detach()
        }
    }

    /// WebKit's print view has the web view show what it has pending before
    /// it turns the window's display off. Once a job leaves the print panel,
    /// AppKit runs it on a thread of its own, where that pass would walk
    /// Ohm's main-actor views and stop the app. There the view skips it, as
    /// WebKit does when the window's display is already off; WebKit displays
    /// the view again on the main thread when the job ends.
    nonisolated override func displayIfNeeded() {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { super.displayIfNeeded() }
    }

    override func becomeFirstResponder() -> Bool {
        guard focusRestoration?.allowsNativeFocusAcquisition != false else {
            return false
        }
        let becameFirstResponder = super.becomeFirstResponder()
        if becameFirstResponder {
            focusRestoration?.remember(self)
        }
        return becameFirstResponder
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    // MARK: - Actions - Swipes

    /// WebKit takes a swipe back through its own list and drops one it has no
    /// entry for. That one goes on to the window, which goes back through the
    /// core: there, the first page of a tab another tab opened closes it.
    override func swipe(with event: NSEvent) {
        guard event.deltaX > 0, !canGoBack else {
            super.swipe(with: event)
            return
        }
        nextResponder?.swipe(with: event)
    }

    /// Records the start WebKit is about to offer to its page. Its reply can
    /// arrive after the scroll ended or a different gesture took its place.
    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began {
            cancelBackSwipe()
            if let direction = backSwipeDirection(for: event) {
                wheelGestureStart = event.timestamp
                reserveBackSwipeEdge(direction: direction)
            }
        }
        super.scrollWheel(with: event)
        if event.phase == .ended || event.phase == .cancelled {
            wheelGestureStart = nil
            releaseBackSwipeEdge()
        }
    }

    func trackBackSwipe(_ event: NSEvent) {
        guard event.timestamp == wheelGestureStart, let direction = backSwipeDirection(for: event),
            backSwipeIndicator == nil, let host = superview as? BrowserWebHostView
        else { return }

        let indicator = BackSwipeIndicator()
        backSwipeIndicator = indicator
        host.addSubview(indicator, positioned: .above, relativeTo: self)
        event.trackSwipeEvent(
            options: [.lockDirection, .clampGestureAmount],
            dampenAmountThresholdMin: min(0, direction), max: max(0, direction)
        ) { [weak self, weak indicator] amount, _, complete, stop in
            guard let self, let indicator, backSwipeIndicator === indicator else {
                stop.pointee = true
                return
            }
            let progress = max(0, direction * amount)
            indicator.show(progress: progress, atEdgeOf: frame, direction: direction)
            guard complete else { return }
            cancelBackSwipe()
            if progress >= 1, !canGoBack { menuHost?.completeBackSwipeFallback() }
        }
    }

    private func backSwipeDirection(for event: NSEvent) -> CGFloat? {
        let direction: CGFloat = userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        guard event.phase == .began, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
            direction * event.scrollingDeltaX > abs(event.scrollingDeltaY),
            NSEvent.isSwipeTrackingFromScrollEventsEnabled, allowsBackForwardNavigationGestures,
            !canGoBack, menuHost?.canUseBackSwipeFallback == true
        else { return nil }
        return direction
    }

    /// WebKit reserves an edge for its own history swipes by disabling its
    /// rubber band there. At the first page it would otherwise consume this
    /// gesture for rubber banding. Briefly reserve the back edge so WebKit
    /// can report the wheel event unused when the page has no scroll to take.
    private func reserveBackSwipeEdge(direction: CGFloat) {
        let edge = direction > 0 ? Self.leftRubberBandEdge : Self.rightRubberBandEdge
        guard let edge, let page = webKitPageReference, edge.read(page) else { return }
        edge.set(page, false)
        restoreBackSwipeEdge = { [weak self] in
            guard self?.webKitPageReference == page else { return }
            edge.set(page, true)
        }
    }

    private func releaseBackSwipeEdge() {
        restoreBackSwipeEdge?()
        restoreBackSwipeEdge = nil
    }

    private static func rubberBandEdge(getter: String, setter: String) -> RubberBandEdge? {
        guard let symbols = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(symbols) }
        guard let getter = dlsym(symbols, getter), let setter = dlsym(symbols, setter) else { return nil }
        return RubberBandEdge(
            read: unsafeBitCast(getter, to: ReadRubberBanding.self),
            set: unsafeBitCast(setter, to: SetRubberBanding.self))
    }

    private func cancelBackSwipe() {
        wheelGestureStart = nil
        releaseBackSwipeEdge()
        backSwipeIndicator?.removeFromSuperview()
        backSwipeIndicator = nil
    }

    // MARK: - Actions - Menus

    /// Adds Ohm's actions ahead of WebKit's native and extension items, led
    /// by WebKit's own row that opens a link in a new tab.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let newTab = menuHost?.opensLinksInCurrentSpace == true ? menu.webKitOpenLinkInNewTabItem() : nil
        menu.removeWebKitSelectionSearch()
        guard let menuHost else { return }
        // Without a capture of what the right-click landed on, Ohm adds no
        // rows of its own, and the new-tab row still leads.
        let context = menuHost.takeMenuContext()
        BrowserPageContextMenu(
            actions: context.map {
                menuHost.contextMenuActions(linkURL: $0.linkURL, selectionText: $0.selectionText)
            } ?? menuHost.pageOnlyContextMenuActions(),
            host: menuHost, view: self
        ).insert(into: menu, leading: newTab)
        guard let context else { return }
        if context.isEditable, let paste = menu.webKitPasteItem {
            let item = NSMenuItem(
                title: String(localized: "Paste and Match Style"), action: #selector(pasteAsPlainTextFromMenu(_:)),
                keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: nil)
            item.target = self
            item.isEnabled = paste.isEnabled
            menu.insertItem(item, at: menu.index(of: paste) + 1)
        }
        if let imageDownloadURL = context.imageDownloadURL,
            let item = menu.webKitDownloadImageItem
        {
            item.target = self
            item.action = #selector(downloadImage(_:))
            item.representedObject = imageDownloadURL
        }
    }

    /// A capture belongs to one menu. Whatever this one did not use is dropped
    /// here, so the next right-click starts from nothing even if its own report
    /// never arrives.
    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        menuHost?.discardSplitViewLinkCapture()
    }

    /// Named apart from `pasteAsPlainText:` so WebKit's own handler is the one
    /// the paste reaches.
    @objc private func pasteAsPlainTextFromMenu(_ sender: NSMenuItem) {
        BrowserPlainTextPaste(for: self)?.perform()
    }

    @objc private func downloadImage(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        menuHost?.downloadImage(from: url)
    }
}

// WebKit's hover observer remains with its adapter. Other native engine views
// use the same host without inheriting WebKit-specific presentation work.
extension BrowserDesktopWebView: BrowserNativePageSurfaceLifecycle {
    func didAttach(to host: BrowserWebHostView) { linkHover?.attach(to: host) }
    func willDetach(from host: BrowserWebHostView) {
        linkHover?.detach(from: host)
        cancelBackSwipe()
    }

    func presentationDidChange(in host: BrowserWebHostView) {
        if host.presentation != .presented { cancelBackSwipe() }
    }
}
