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
    private static let utf16PlainTextPasteboardType = NSPasteboard.PasteboardType("public.utf16-external-plain-text")
    private static let webURLsWithTitlesPasteboardType = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")
    private static let secondaryLinkPasteboardTypes: Set<NSPasteboard.PasteboardType> = [
        .init("com.apple.WebKit.custom-pasteboard-data"), .init("com.apple.webarchive"),
        .init("Apple Web Archive pasteboard type"),
    ]
    private static let filePromisePasteboardTypes: Set<NSPasteboard.PasteboardType> = [
        .init("com.apple.pasteboard.promised-file-content-type"), .init("com.apple.pasteboard.promised-file-url"),
        .init("com.apple.pasteboard.promised-suggested-file-name"), .init("com.apple.pasteboard.promised-file-name"),
        .init("NSFilesPromisePboardType"), .init("com.apple.NSFilePromiseItemMetaData"),
    ]
    private static let htmlHrefAttributeRegex = try! NSRegularExpression(
        pattern: #"(?i)(\bhref\s*=\s*)(["'])([^"']*)\2"#)
    private static let htmlTextNodeRegex = try! NSRegularExpression(pattern: #"(?<=>)(\s*)([^<]*?)(\s*)(?=<)"#)
    private static let externalDragLifetime: TimeInterval = 2.0
    private static let backSwipeEdgeReleaseDelay: Duration = .seconds(2)
    private static let backSwipeDirectionDeadzone: CGFloat = 2
    private static let backSwipeHorizontalRatio: CGFloat = 1.5

    // MARK: - Variables

    /// The page that owns this view. Weak because the page owns it.
    weak var menuHost: BrowserPage?
    /// The page-owned record of this view's public AppKit editing responder.
    weak var focusRestoration: BrowserWebFocusRestorationController?
    weak var linkHover: BrowserLinkHoverController?
    weak var linkDrag: BrowserLinkDragController?
    /// Told each time the view joins or leaves a window, while an agent holds its page.
    var onWindowChange: (() -> Void)?
    private var lastPersonInput: BrowserPersonInput?
    private var wheelGestureStart: TimeInterval?
    private var latchedBackSwipeDirection: CGFloat?
    private var awaitingBackSwipeDirection = false
    private var pendingBackSwipeDelta = CGPoint.zero
    private var backSwipeIndicator: BackSwipeIndicator?
    private var restoreBackSwipeEdge: (() -> Void)?
    private var backSwipeEdgeTimeout: Task<Void, Never>?
    private var backSwipeWindowResignObserver: NSObjectProtocol?
    private var pendingExternalLinkDrag: (url: URL, label: String?)?
    private var pendingExternalLinkDragTime: TimeInterval = 0
    private var backgroundMediaSuspendTask: Task<Void, Never>?
    private var hasSuspendedBackgroundMedia = false

    /// The person's click or key press the page may still be answering.
    var personInput: BrowserPersonInput? { lastPersonInput.flatMap { $0.isRecent ? $0 : nil } }

    var isBackSwiping: Bool { wheelGestureStart != nil || backSwipeIndicator != nil }

    private var webKitPageReference: OpaquePointer? {
        let selector = Self.pageReferenceSelector
        guard responds(to: selector) else { return nil }
        return unsafeBitCast(method(for: selector), to: WebKitPageReference.self)(self, selector)
    }

    // MARK: - Actions - Presentation and input

    override func mouseDown(with event: NSEvent) {
        recordPersonInput(event)
        pendingExternalLinkDrag = nil
        linkDrag?.mouseDown(event)
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        recordPersonInput(event)
        super.mouseUp(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        recordPersonInput(event)
        super.otherMouseUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
        recordPersonInput(event)
        super.keyDown(with: event)
    }

    private func recordPersonInput(_ event: NSEvent) {
        guard let input = BrowserPersonInput(event) else { return }
        lastPersonInput = input
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if superview !== newSuperview {
            pendingExternalLinkDrag = nil
            linkHover?.detach()
            linkDrag?.detach()
            cancelBackSwipe()
        }
        super.viewWillMove(toSuperview: newSuperview)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            pendingExternalLinkDrag = nil
            linkHover?.invalidate()
            linkDrag?.detach()
            cancelBackSwipe()
        }
        onWindowChange?()
    }

    func recordExternalLinkDrag(url: URL, label: String?) {
        pendingExternalLinkDrag = (url: url, label: label)
        pendingExternalLinkDragTime = ProcessInfo.processInfo.systemUptime
    }

    override func beginDraggingSession(
        with items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource
    ) -> NSDraggingSession {
        let pending = takePendingExternalLinkDrag()
        guard let core = menuHost?.downloadCenter.core else {
            return super.beginDraggingSession(with: items, event: event, source: source)
        }
        let result = sanitizeDraggingItems(items, fallbackLink: pending, core: core)
        let session = super.beginDraggingSession(with: result.items, event: event, source: source)
        if !result.hasFilePromise && (result.hasOpaqueItem || pending != nil) {
            sanitizeDraggingPasteboard(session.draggingPasteboard, fallbackLink: pending, core: core)
        }
        return session
    }

    /// AppKit runs print jobs off the main thread, where WebKit's display pass would touch main-actor views.
    nonisolated override func displayIfNeeded() {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { super.displayIfNeeded() }
    }

    override func becomeFirstResponder() -> Bool {
        guard focusRestoration?.allowsNativeFocusAcquisition != false else { return false }
        let becameFirstResponder = super.becomeFirstResponder()
        if becameFirstResponder { focusRestoration?.remember(self) }
        return becameFirstResponder
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Actions - Swipes

    /// Forwards unhandled back swipes to the window so core closes opener-created tabs on their first page.
    override func swipe(with event: NSEvent) {
        guard event.deltaX > 0, !canGoBack else {
            super.swipe(with: event)
            return
        }
        nextResponder?.swipe(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began {
            cancelBackSwipe()
            awaitingBackSwipeDirection = true
            latchBackSwipeIfNeeded(for: event)
        } else if event.phase == .changed, awaitingBackSwipeDirection {
            latchBackSwipeIfNeeded(for: event)
        }
        super.scrollWheel(with: event)
        if event.phase == .ended || event.phase == .cancelled {
            awaitingBackSwipeDirection = false
            pendingBackSwipeDelta = .zero
            if backSwipeIndicator == nil {
                cancelBackSwipe()
            } else {
                wheelGestureStart = nil
            }
        }
    }

    func trackBackSwipe(_ event: NSEvent) {
        guard let start = wheelGestureStart, let direction = latchedBackSwipeDirection,
            event.timestamp >= start, event.phase == .began || event.phase == .changed,
            canStartBackSwipe(for: event), backSwipeIndicator == nil,
            let host = superview as? BrowserWebHostView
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

    private func canStartBackSwipe(for event: NSEvent) -> Bool {
        event.hasPreciseScrollingDeltas && event.momentumPhase.isEmpty
            && NSEvent.isSwipeTrackingFromScrollEventsEnabled && allowsBackForwardNavigationGestures
            && !canGoBack && menuHost?.canUseBackSwipeFallback == true
    }

    private func latchBackSwipeIfNeeded(for event: NSEvent) {
        guard canStartBackSwipe(for: event) else {
            awaitingBackSwipeDirection = false
            pendingBackSwipeDelta = .zero
            return
        }
        pendingBackSwipeDelta.x += event.scrollingDeltaX
        pendingBackSwipeDelta.y += event.scrollingDeltaY
        let absX = abs(pendingBackSwipeDelta.x)
        let absY = abs(pendingBackSwipeDelta.y)
        guard absX >= Self.backSwipeDirectionDeadzone || absY >= Self.backSwipeDirectionDeadzone else { return }
        awaitingBackSwipeDirection = false
        let direction: CGFloat = userInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let forwardDelta = direction * pendingBackSwipeDelta.x
        pendingBackSwipeDelta = .zero
        guard forwardDelta >= Self.backSwipeDirectionDeadzone, absX > absY * Self.backSwipeHorizontalRatio else {
            return
        }
        wheelGestureStart = event.timestamp
        latchedBackSwipeDirection = direction
        reserveBackSwipeEdge(direction: direction)
    }

    /// Briefly disables rubber banding on the back edge so WebKit reports unused wheel events at page start.
    private func reserveBackSwipeEdge(direction: CGFloat) {
        if let edge = direction > 0 ? Self.leftRubberBandEdge : Self.rightRubberBandEdge,
            let page = webKitPageReference, edge.read(page)
        {
            edge.set(page, false)
            restoreBackSwipeEdge = { [weak self] in
                guard self?.webKitPageReference == page else { return }
                edge.set(page, true)
            }
        }
        backSwipeEdgeTimeout?.cancel()
        backSwipeEdgeTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.backSwipeEdgeReleaseDelay) } catch { return }
            self?.cancelBackSwipe()
        }
        if let window {
            if let existing = backSwipeWindowResignObserver { NotificationCenter.default.removeObserver(existing) }
            backSwipeWindowResignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.cancelBackSwipe() } }
        }
    }

    private func releaseBackSwipeEdge() {
        backSwipeEdgeTimeout?.cancel()
        backSwipeEdgeTimeout = nil
        if let observer = backSwipeWindowResignObserver {
            NotificationCenter.default.removeObserver(observer)
            backSwipeWindowResignObserver = nil
        }
        restoreBackSwipeEdge?()
        restoreBackSwipeEdge = nil
    }

    private static func rubberBandEdge(getter: String, setter: String) -> RubberBandEdge? {
        guard let symbols = dlopen(nil, RTLD_LAZY) else { return nil }
        defer { dlclose(symbols) }
        guard let getter = dlsym(symbols, getter), let setter = dlsym(symbols, setter) else { return nil }
        return .init(
            read: unsafeBitCast(getter, to: ReadRubberBanding.self),
            set: unsafeBitCast(setter, to: SetRubberBanding.self))
    }

    private func cancelBackSwipe() {
        awaitingBackSwipeDirection = false
        pendingBackSwipeDelta = .zero
        wheelGestureStart = nil
        latchedBackSwipeDirection = nil
        releaseBackSwipeEdge()
        backSwipeIndicator?.removeFromSuperview()
        backSwipeIndicator = nil
    }

    // MARK: - Actions - Menus

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let context = menuHost?.takeMenuContext()
        menu.removeWebKitItems(.webKitSearchWeb)
        Self.configureAddressItems(
            in: menu, for: context, target: self, copy: #selector(copyLink(_:)),
            share: { [weak menuHost] in menuHost?.shareMenuItem(for: $0) })
        guard let menuHost else { return }
        let newTab = configureNewWindowItems(in: menu, for: context, opensTabs: menuHost.opensLinksInCurrentSpace)
        BrowserPageContextMenu(
            actions: context.map {
                menuHost.contextMenuActions(
                    linkURL: $0.linkURL, selectionText: $0.selectionText, isEditable: $0.isEditable)
            } ?? menuHost.pageOnlyContextMenuActions(),
            host: menuHost, view: self
        ).insert(into: menu, leading: newTab)
        guard let context else { return }
        if context.isEditable, let paste = menu.webKitItem(.webKitPaste) {
            let item = NSMenuItem(
                title: String(localized: "Paste and Match Style"), action: #selector(pasteAsPlainTextFromMenu(_:)),
                keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: nil)
            item.target = self
            item.isEnabled = paste.isEnabled
            menu.insertItem(item, at: menu.index(of: paste) + 1)
        }
        if let imageDownloadURL = context.imageDownloadURL {
            menu.rebindWebKitItem(
                .webKitDownloadImage, to: imageDownloadURL, target: self, action: #selector(downloadImage(_:)))
        }
    }

    /// Sends every WebKit item that hands out an address through Super Copy. One whose address the page's report
    /// doesn't give is dropped, since WebKit would hand out the address as it is.
    static func configureAddressItems(
        in menu: NSMenu, for context: BrowserDesktopWebViewMenuContext?, target: AnyObject, copy: Selector,
        share: (URL) -> NSMenuItem?
    ) {
        // WebKit offers these for a link or media, whose address its Share item hands out. Without them it shares text
        // or an image. Media that hasn't loaded has its controls item alone.
        let sharesAddress = [.webKitCopyLink, .webKitCopyMediaLink, .webKitShowHideMediaControls]
            .contains { menu.webKitItem($0) != nil }
        let sharedURL = context?.linkURL ?? context?.mediaLinkURL
        if let item = menu.webKitItem(.webKitShareMenu), sharesAddress || sharedURL != nil {
            if let cleaned = sharedURL.flatMap(share) {
                cleaned.identifier = .webKitShareMenu
                menu.insertItem(cleaned, at: menu.index(of: item))
            }
            menu.removeItem(item)
        }
        menu.rebindWebKitItem(.webKitCopyLink, to: context?.linkURL, target: target, action: copy)
        menu.rebindWebKitItem(.webKitCopyMediaLink, to: context?.mediaLinkURL, target: target, action: copy)
        menu.removeWebKitItems(.webKitCopyLinkWithHighlight)
        if let imageURL = context?.imageLinkURL,
            let image = menu.webKitItem(.webKitCopyImage) ?? menu.webKitItem(.webKitDownloadImage)
        {
            let item = NSMenuItem(title: String(localized: "Copy Image Link"), action: copy, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
            item.target = target
            item.representedObject = imageURL
            menu.insertItem(item, at: menu.index(of: image) + 1)
        }
    }

    /// Names WebKit's new-window items for where Ohm opens them, and answers the link's.
    ///
    /// A tab's page opens them as tabs. A Peek or Mini Window would load them over its own page, so an image or media
    /// with an address opens in a Mini Window there instead, and the rest go: Ohm has its own item for a link.
    private func configureNewWindowItems(
        in menu: NSMenu, for context: BrowserDesktopWebViewMenuContext?, opensTabs: Bool
    ) -> NSMenuItem? {
        let isAudio = context?.mediaType == .audio
        guard opensTabs else {
            let symbol = "macwindow.badge.plus"
            menu.removeWebKitItems(.webKitOpenLinkInNewWindow, .webKitOpenFrameInNewWindow)
            menu.renameWebKitItem(
                .webKitOpenImageInNewWindow, String(localized: "Open Image in New Mini Window"), symbol: symbol)
            menu.renameWebKitItem(
                .webKitOpenMediaInNewWindow,
                isAudio
                    ? String(localized: "Open Audio in New Mini Window")
                    : String(localized: "Open Video in New Mini Window"), symbol: symbol)
            let action = #selector(openInQuickWindow(_:))
            menu.rebindWebKitItem(
                .webKitOpenImageInNewWindow, to: context?.imageLinkURL, target: self, action: action)
            menu.rebindWebKitItem(
                .webKitOpenMediaInNewWindow, to: context?.mediaLinkURL, target: self, action: action)
            return nil
        }
        let symbol = "plus.square.on.square"
        menu.renameWebKitItem(.webKitOpenImageInNewWindow, String(localized: "Open Image in New Tab"), symbol: symbol)
        menu.renameWebKitItem(
            .webKitOpenMediaInNewWindow,
            isAudio ? String(localized: "Open Audio in New Tab") : String(localized: "Open Video in New Tab"),
            symbol: symbol)
        menu.renameWebKitItem(.webKitOpenFrameInNewWindow, String(localized: "Open Frame in New Tab"), symbol: symbol)
        return menu.renameWebKitItem(
            .webKitOpenLinkInNewWindow, String(localized: "Open Link in New Tab"), symbol: symbol)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        menuHost?.discardSplitViewLinkCapture()
    }

    @objc private func pasteAsPlainTextFromMenu(_ sender: NSMenuItem) { BrowserPlainTextPaste(for: self)?.perform() }
    @objc private func downloadImage(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        menuHost?.downloadImage(from: url)
    }
    @objc private func copyLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        menuHost?.copyLink(to: url)
    }
    @objc private func openInQuickWindow(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        menuHost?.openInQuickWindow(url)
    }

    // MARK: - Actions - Drag Sanitization

    private func takePendingExternalLinkDrag() -> (url: URL, label: String?)? {
        defer { pendingExternalLinkDrag = nil }
        guard let pending = pendingExternalLinkDrag,
            ProcessInfo.processInfo.systemUptime - pendingExternalLinkDragTime <= Self.externalDragLifetime
        else { return nil }
        return pending
    }

    private func sanitizeDraggingItems(
        _ items: [NSDraggingItem], fallbackLink: (url: URL, label: String?)?, core: OhmKernel
    ) -> (items: [NSDraggingItem], hasOpaqueItem: Bool, hasFilePromise: Bool) {
        func replacing(_ original: NSDraggingItem, writer: any NSPasteboardWriting) -> NSDraggingItem {
            let updated = NSDraggingItem(pasteboardWriter: writer)
            updated.draggingFrame = original.draggingFrame
            updated.imageComponentsProvider = original.imageComponentsProvider
            return updated
        }
        var sanitized: [NSDraggingItem] = []
        sanitized.reserveCapacity(items.count)
        var hasOpaqueItem = false
        var hasFilePromise = false

        for item in items {
            switch item.item {
            case is NSFilePromiseProvider:
                hasFilePromise = true
                sanitized.append(item)
            case let pb as NSPasteboardItem:
                if Self.hasFilePromiseType(pb) {
                    hasFilePromise = true
                    sanitized.append(item)
                } else if let result = sanitizedPasteboardItem(pb, fallbackLink: fallbackLink, core: core) {
                    if let replacement = result { sanitized.append(replacing(item, writer: replacement)) }
                } else {
                    sanitized.append(item)
                }
            case let nsURL as NSURL where ExternalWebLink.accepts(nsURL as URL):
                let url = nsURL as URL
                let title = fallbackLink.flatMap { $0.url == url ? $0.label : nil }
                guard let cleaned = core.linkToCopy(url, title: title).url else { continue }
                sanitized.append(cleaned != url ? replacing(item, writer: cleaned as NSURL) : item)
            case let nsString as NSString where fallbackLink?.url.absoluteString == (nsString as String):
                guard let link = fallbackLink, let cleaned = core.linkToCopy(link.url, title: link.label).url else {
                    continue
                }
                let writer: any NSPasteboardWriting = cleaned.absoluteString as NSString
                sanitized.append(cleaned != link.url ? replacing(item, writer: writer) : item)
            default:
                hasOpaqueItem = true
                sanitized.append(item)
            }
        }
        return (sanitized, hasOpaqueItem, hasFilePromise)
    }

    private func sanitizeDraggingPasteboard(
        _ pasteboard: NSPasteboard, fallbackLink: (url: URL, label: String?)?, core: OhmKernel
    ) {
        // Never clear a pasteboard carrying file promises (drops NSFilePromiseProvider delegate).
        guard let existingItems = pasteboard.pasteboardItems, !existingItems.isEmpty,
            !existingItems.contains(where: Self.hasFilePromiseType)
        else { return }
        var changed = false
        var replacements: [NSPasteboardItem] = []
        replacements.reserveCapacity(existingItems.count)
        for item in existingItems {
            if let result = sanitizedPasteboardItem(item, fallbackLink: fallbackLink, core: core) {
                changed = true
                if let replacement = result { replacements.append(replacement) }
            } else {
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) { copy.setData(data, forType: type) }
                }
                replacements.append(copy)
            }
        }
        guard changed else { return }
        pasteboard.clearContents()
        if !replacements.isEmpty { pasteboard.writeObjects(replacements) }
    }

    private static func hasFilePromiseType(_ item: NSPasteboardItem) -> Bool {
        item.types.contains { filePromisePasteboardTypes.contains($0) }
    }

    /// Returns `.none` when unchanged, `.some(nil)` when dropped, or `.some(item)` with sanitized URLs.
    private func sanitizedPasteboardItem(
        _ item: NSPasteboardItem, fallbackLink: (url: URL, label: String?)?, core: OhmKernel
    ) -> NSPasteboardItem?? {
        var replacements: [String: String] = [:]
        var dropped = Set<String>()
        var changed = false

        func clean(_ url: URL, raw: String, title: String?) -> String? {
            if let cleaned = core.linkToCopy(url, title: title).url?.absoluteString {
                if cleaned != raw {
                    replacements[raw] = cleaned
                    replacements[url.absoluteString] = cleaned
                    changed = true
                }
                return cleaned
            }
            dropped.insert(raw)
            dropped.insert(url.absoluteString)
            changed = true
            return nil
        }

        var sanitizedURLValue: String?
        if let raw = item.string(forType: .URL), let url = Self.parsedWebURL(raw) {
            let cleaned = clean(url, raw: raw, title: fallbackLink.flatMap { $0.url == url ? $0.label : nil })
            if cleaned != raw { sanitizedURLValue = cleaned }
        }

        var sanitizedPlist: [Any]?
        if let plist = item.propertyList(forType: Self.webURLsWithTitlesPasteboardType) as? [Any], plist.count == 2,
            let urls = plist[0] as? [String], let titles = plist[1] as? [String], urls.count == titles.count
        {
            var newURLs: [String] = []
            var newTitles: [String] = []
            var plistChanged = false
            for (raw, title) in zip(urls, titles) {
                guard let parsed = Self.parsedWebURL(raw) else {
                    newURLs.append(raw)
                    newTitles.append(title)
                    continue
                }
                let label = title.isEmpty ? fallbackLink.flatMap { $0.url == parsed ? $0.label : nil } : title
                if let cleaned = clean(parsed, raw: raw, title: label) {
                    if cleaned != raw { plistChanged = true }
                    newURLs.append(cleaned)
                    newTitles.append(title)
                } else {
                    plistChanged = true
                }
            }
            if plistChanged { sanitizedPlist = [newURLs, newTitles] }
        }

        if let link = fallbackLink, replacements.isEmpty, dropped.isEmpty {
            let fallback = link.url.absoluteString
            if item.string(forType: .string) == fallback
                || item.string(forType: Self.utf16PlainTextPasteboardType) == fallback
            {
                _ = clean(link.url, raw: fallback, title: link.label)
            }
        }

        guard changed else { return .none }
        let copy = NSPasteboardItem()
        for type in item.types where !Self.secondaryLinkPasteboardTypes.contains(type) {
            switch type {
            case .URL:
                if let sanitizedURLValue {
                    copy.setString(sanitizedURLValue, forType: type)
                } else if let raw = item.string(forType: type), !dropped.contains(raw) {
                    copy.setString(replacements[raw] ?? raw, forType: type)
                }
            case Self.webURLsWithTitlesPasteboardType:
                if let sanitizedPlist, let first = sanitizedPlist.first as? [String], !first.isEmpty {
                    copy.setPropertyList(sanitizedPlist, forType: type)
                }
            case .string, Self.utf16PlainTextPasteboardType:
                if let raw = item.string(forType: type), !dropped.contains(raw) {
                    copy.setString(replacements[raw] ?? raw, forType: type)
                }
            case .html:
                if let html = item.string(forType: type), !Self.htmlContainsExactURL(html, urls: dropped) {
                    copy.setString(Self.rewriteHTML(html, replacements: replacements), forType: type)
                }
            default:
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
        }
        return .some(copy.types.isEmpty ? nil : copy)
    }

    private static func parsedWebURL(_ string: String) -> URL? {
        guard
            let url = URL(string: string, encodingInvalidCharacters: false)
                ?? URL(dataRepresentation: Data(string.utf8), relativeTo: nil),
            ExternalWebLink.accepts(url)
        else { return nil }
        return url
    }

    private static func htmlEscaped(_ value: String) -> String { value.replacingOccurrences(of: "&", with: "&amp;") }

    /// Replaces exact URL matches inside HTML `href` attribute values and element text nodes.
    static func rewriteHTML(_ html: String, replacements: [String: String]) -> String {
        guard !replacements.isEmpty else { return html }
        var lookup: [String: String] = [:]
        lookup.reserveCapacity(replacements.count * 2)
        for (raw, cleaned) in replacements {
            lookup[raw] = cleaned
            lookup[htmlEscaped(raw)] = htmlEscaped(cleaned)
        }
        let withAttributes = replaceRegexMatches(in: html, regex: htmlHrefAttributeRegex) { nsHTML, match in
            guard let replacement = lookup[nsHTML.substring(with: match.range(at: 3))] else { return nil }
            let prefix = nsHTML.substring(with: match.range(at: 1))
            let quote = nsHTML.substring(with: match.range(at: 2))
            return prefix + quote + replacement + quote
        }
        return replaceRegexMatches(in: withAttributes, regex: htmlTextNodeRegex) { nsHTML, match in
            guard let replacement = lookup[nsHTML.substring(with: match.range(at: 2))] else { return nil }
            return nsHTML.substring(with: match.range(at: 1)) + replacement + nsHTML.substring(with: match.range(at: 3))
        }
    }

    /// Returns whether `html` contains any URL in `urls` as an exact `href` attribute value or text node.
    static func htmlContainsExactURL(_ html: String, urls: Set<String>) -> Bool {
        guard !urls.isEmpty else { return false }
        var targets = Set<String>()
        targets.reserveCapacity(urls.count * 2)
        for url in urls {
            targets.insert(url)
            targets.insert(htmlEscaped(url))
        }
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        func contains(regex: NSRegularExpression, group: Int) -> Bool {
            var found = false
            regex.enumerateMatches(in: html, range: fullRange) { match, _, stop in
                guard let match, targets.contains(nsHTML.substring(with: match.range(at: group))) else { return }
                found = true
                stop.pointee = true
            }
            return found
        }
        return contains(regex: htmlHrefAttributeRegex, group: 3) || contains(regex: htmlTextNodeRegex, group: 2)
    }

    private static func replaceRegexMatches(
        in string: String, regex: NSRegularExpression,
        transform: (NSString, NSTextCheckingResult) -> String?
    ) -> String {
        let nsString = string as NSString
        let matches = regex.matches(in: string, range: NSRange(location: 0, length: nsString.length))
        guard !matches.isEmpty else { return string }
        var mutable: NSMutableString?
        for match in matches.reversed() {
            guard let replacement = transform(nsString, match) else { continue }
            let buffer = mutable ?? NSMutableString(string: string)
            mutable = buffer
            buffer.replaceCharacters(in: match.range, with: replacement)
        }
        return mutable.map { $0 as String } ?? string
    }
}

extension BrowserDesktopWebView: BrowserNativePageSurfaceLifecycle {
    var shouldKeepInWindowOnDismantle: Bool {
        guard let menuHost else { return false }
        guard let pool = menuHost.host, let context = menuHost.navigationContext, pool.presentationWindow === window
        else { return true }
        return pool.presentedTabIDs.contains(context.tabID)
    }

    func didAttach(to host: BrowserWebHostView) {
        if host.presentation == .presented {
            linkHover?.attach(to: host)
            resumeBackgroundMediaIfNeeded()
        } else {
            scheduleBackgroundMediaSuspensionIfEligible()
        }
    }

    func willDetach(from host: BrowserWebHostView) {
        linkHover?.detach(from: host)
        cancelBackSwipe()
        scheduleBackgroundMediaSuspensionIfEligible()
    }

    func presentationDidChange(in host: BrowserWebHostView) {
        if host.presentation == .presented {
            linkHover?.attach(to: host)
            resumeBackgroundMediaIfNeeded()
        } else {
            linkHover?.detach(from: host)
            cancelBackSwipe()
            scheduleBackgroundMediaSuspensionIfEligible()
        }
    }

    private func resumeBackgroundMediaIfNeeded() {
        backgroundMediaSuspendTask?.cancel()
        backgroundMediaSuspendTask = nil
        guard hasSuspendedBackgroundMedia else { return }
        hasSuspendedBackgroundMedia = false
        setAllMediaPlaybackSuspended(false)
    }

    /// Suspends silent or muted media decoding in off-screen tabs so hidden players and muted autoplay feeds
    /// stop waking WebKit.GPU, while leaving unmuted background audio, PiP, capture, and staged agent pages active.
    private func scheduleBackgroundMediaSuspensionIfEligible() {
        backgroundMediaSuspendTask?.cancel()
        backgroundMediaSuspendTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            self.backgroundMediaSuspendTask = nil
            let isPresented =
                (self.superview as? BrowserWebHostView)?.presentation == .presented
                && self.window != nil
            guard !isPresented, self.onWindowChange == nil,
                self.cameraCaptureState == .none, self.microphoneCaptureState == .none,
                self.menuHost?.pictureInPicture?.protectsPageResidency != true
            else { return }
            self.requestMediaPlaybackState { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let stillHidden =
                        !((self.superview as? BrowserWebHostView)?.presentation == .presented && self.window != nil)
                    guard stillHidden, self.onWindowChange == nil,
                        self.cameraCaptureState == .none, self.microphoneCaptureState == .none,
                        self.menuHost?.pictureInPicture?.protectsPageResidency != true
                    else { return }
                    if state != .playing {
                        self.hasSuspendedBackgroundMedia = true
                        self.setAllMediaPlaybackSuspended(true)
                    }
                }
            }
        }
    }
}
