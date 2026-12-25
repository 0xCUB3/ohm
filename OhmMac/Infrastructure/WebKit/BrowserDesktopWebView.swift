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
    private static let webKitCustomPasteboardDataType = NSPasteboard.PasteboardType(
        "com.apple.WebKit.custom-pasteboard-data")
    private static let webArchivePasteboardType = NSPasteboard.PasteboardType("com.apple.webarchive")
    private static let legacyWebArchivePasteboardType = NSPasteboard.PasteboardType("Apple Web Archive pasteboard type")
    private static let secondaryLinkPasteboardTypes: Set<NSPasteboard.PasteboardType> = [
        webKitCustomPasteboardDataType, webArchivePasteboardType, legacyWebArchivePasteboardType,
    ]
    private static let filePromisePasteboardTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-content-type"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-suggested-file-name"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-name"),
        NSPasteboard.PasteboardType("NSFilesPromisePboardType"),
        NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
    ]
    private static let htmlHrefAttributeRegex = try! NSRegularExpression(
        pattern: #"(?i)(\bhref\s*=\s*)(["'])([^"']*)\2"#
    )
    private static let htmlTextNodeRegex = try! NSRegularExpression(
        pattern: #"(?<=>)(\s*)([^<]*?)(\s*)(?=<)"#
    )
    private static let externalDragLifetime: TimeInterval = 2.0
    private static let backSwipeEdgeReleaseDelay: Duration = .seconds(2)

    // MARK: - Variables

    /// The page that owns this view. Weak because the page owns it.
    weak var menuHost: BrowserPage?
    /// The page-owned record of this view's public AppKit editing responder.
    weak var focusRestoration: BrowserWebFocusRestorationController?
    weak var linkHover: BrowserLinkHoverController?
    weak var linkDrag: BrowserLinkDragController?
    /// Told each time the view joins or leaves a window, while an agent holds its page.
    var onWindowChange: (() -> Void)?
    private var wheelGestureStart: TimeInterval?
    private var backSwipeIndicator: BackSwipeIndicator?
    private var restoreBackSwipeEdge: (() -> Void)?
    private var backSwipeEdgeTimeout: Task<Void, Never>?
    private var backSwipeWindowResignObserver: NSObjectProtocol?
    private var pendingExternalLinkDrag: (url: URL, label: String?)?
    private var pendingExternalLinkDragTime: TimeInterval = 0

    var isBackSwiping: Bool { wheelGestureStart != nil || backSwipeIndicator != nil }

    private var webKitPageReference: OpaquePointer? {
        let selector = Self.pageReferenceSelector
        guard responds(to: selector) else { return nil }
        let getter = unsafeBitCast(method(for: selector), to: WebKitPageReference.self)
        return getter(self, selector)
    }

    // MARK: - Actions - Presentation and input

    override func mouseDown(with event: NSEvent) {
        pendingExternalLinkDrag = nil
        linkDrag?.mouseDown(event)
        super.mouseDown(with: event)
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
        backSwipeEdgeTimeout?.cancel()
        backSwipeEdgeTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.backSwipeEdgeReleaseDelay) } catch { return }
            self?.releaseBackSwipeEdge()
        }
        if let window {
            if let existing = backSwipeWindowResignObserver {
                NotificationCenter.default.removeObserver(existing)
            }
            backSwipeWindowResignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseBackSwipeEdge() }
            }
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
        Self.configureCopyLinkItem(
            in: menu,
            linkURL: context?.linkURL,
            target: self,
            action: #selector(copyLink(_:))
        )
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

    /// Rebinds WebKit's native Copy Link item to Ohm's Super Copy action when a
    /// validated link capture exists, or removes it (fail closed) otherwise.
    static func configureCopyLinkItem(
        in menu: NSMenu,
        linkURL: URL?,
        target: AnyObject,
        action: Selector
    ) {
        guard let linkURL else {
            for item in menu.items.reversed() where item.identifier == .copyLink {
                menu.removeItem(at: menu.index(of: item))
            }
            return
        }
        for item in menu.items where item.identifier == .copyLink {
            item.target = target
            item.action = action
            item.representedObject = linkURL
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

    @objc private func copyLink(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, let menuHost else { return }
        BrowserPageLinkClipboard.copy(menuHost.downloadCenter.core.linkToCopy(url))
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
        var sanitized: [NSDraggingItem] = []
        sanitized.reserveCapacity(items.count)
        var hasOpaqueItem = false
        var hasFilePromise = false

        for draggingItem in items {
            if draggingItem.item is NSFilePromiseProvider {
                hasFilePromise = true
                sanitized.append(draggingItem)
            } else if let pasteboardItem = draggingItem.item as? NSPasteboardItem {
                if Self.hasFilePromiseType(pasteboardItem) {
                    hasFilePromise = true
                    sanitized.append(draggingItem)
                } else if let replacement = sanitizedPasteboardItem(
                    pasteboardItem, fallbackLink: fallbackLink, core: core)
                {
                    if let replacement {
                        let updated = NSDraggingItem(pasteboardWriter: replacement)
                        updated.draggingFrame = draggingItem.draggingFrame
                        updated.imageComponentsProvider = draggingItem.imageComponentsProvider
                        sanitized.append(updated)
                    }
                } else {
                    sanitized.append(draggingItem)
                }
            } else if let nsURL = draggingItem.item as? NSURL, let url = nsURL as URL?, ExternalWebLink.accepts(url) {
                let title = fallbackLink.flatMap { $0.url == url ? $0.label : nil }
                guard let cleanedURL = core.linkToCopy(url, title: title).url else { continue }
                if cleanedURL != url {
                    let updated = NSDraggingItem(pasteboardWriter: cleanedURL as NSURL)
                    updated.draggingFrame = draggingItem.draggingFrame
                    updated.imageComponentsProvider = draggingItem.imageComponentsProvider
                    sanitized.append(updated)
                } else {
                    sanitized.append(draggingItem)
                }
            } else if let nsString = draggingItem.item as? NSString,
                let fallbackLink,
                (nsString as String) == fallbackLink.url.absoluteString
            {
                guard let cleanedURL = core.linkToCopy(fallbackLink.url, title: fallbackLink.label).url else {
                    continue
                }
                if cleanedURL != fallbackLink.url {
                    let updated = NSDraggingItem(pasteboardWriter: cleanedURL.absoluteString as NSString)
                    updated.draggingFrame = draggingItem.draggingFrame
                    updated.imageComponentsProvider = draggingItem.imageComponentsProvider
                    sanitized.append(updated)
                } else {
                    sanitized.append(draggingItem)
                }
            } else {
                hasOpaqueItem = true
                sanitized.append(draggingItem)
            }
        }
        return (sanitized, hasOpaqueItem, hasFilePromise)
    }

    private func sanitizeDraggingPasteboard(
        _ pasteboard: NSPasteboard, fallbackLink: (url: URL, label: String?)?, core: OhmKernel
    ) {
        guard let existingItems = pasteboard.pasteboardItems, !existingItems.isEmpty else { return }
        // Never clear a pasteboard carrying file promises (e.g. image drags to Finder),
        // because clearing drops the underlying NSFilePromiseProvider delegate.
        if existingItems.contains(where: Self.hasFilePromiseType) {
            return
        }
        var changed = false
        var replacements: [NSPasteboardItem] = []
        replacements.reserveCapacity(existingItems.count)

        for item in existingItems {
            if let result = sanitizedPasteboardItem(item, fallbackLink: fallbackLink, core: core) {
                changed = true
                if let replacement = result {
                    replacements.append(replacement)
                }
            } else {
                replacements.append(clonePasteboardItem(item))
            }
        }
        guard changed else { return }
        pasteboard.clearContents()
        if !replacements.isEmpty {
            pasteboard.writeObjects(replacements)
        }
    }

    private static func hasFilePromiseType(_ item: NSPasteboardItem) -> Bool {
        item.types.contains { filePromisePasteboardTypes.contains($0) }
    }

    /// Returns `.none` when no sanitization is needed, `.some(nil)` when the item must be dropped
    /// because preparation failed, or `.some(item)` with sanitized URL payloads.
    private func sanitizedPasteboardItem(
        _ item: NSPasteboardItem, fallbackLink: (url: URL, label: String?)?, core: OhmKernel
    ) -> NSPasteboardItem?? {
        var urlReplacements: [String: String] = [:]
        var droppedRawURLs = Set<String>()
        var changed = false

        var sanitizedURLValue: String?
        if let rawURLString = item.string(forType: .URL), let rawURL = Self.parsedWebURL(rawURLString) {
            let title = fallbackLink.flatMap { $0.url == rawURL ? $0.label : nil }
            if let cleaned = core.linkToCopy(rawURL, title: title).url?.absoluteString {
                if cleaned != rawURLString {
                    urlReplacements[rawURLString] = cleaned
                    urlReplacements[rawURL.absoluteString] = cleaned
                    sanitizedURLValue = cleaned
                    changed = true
                }
            } else {
                droppedRawURLs.insert(rawURLString)
                droppedRawURLs.insert(rawURL.absoluteString)
                changed = true
            }
        }

        var sanitizedURLsWithTitles: [Any]?
        if let plist = item.propertyList(forType: Self.webURLsWithTitlesPasteboardType) as? [Any],
            plist.count == 2,
            let urls = plist[0] as? [String],
            let titles = plist[1] as? [String],
            urls.count == titles.count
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
                let effectiveTitle = title.isEmpty ? fallbackLink.flatMap { $0.url == parsed ? $0.label : nil } : title
                if let cleaned = core.linkToCopy(parsed, title: effectiveTitle).url?.absoluteString {
                    if cleaned != raw {
                        urlReplacements[raw] = cleaned
                        urlReplacements[parsed.absoluteString] = cleaned
                        plistChanged = true
                    }
                    newURLs.append(cleaned)
                    newTitles.append(title)
                } else {
                    droppedRawURLs.insert(raw)
                    droppedRawURLs.insert(parsed.absoluteString)
                    plistChanged = true
                }
            }
            if plistChanged {
                sanitizedURLsWithTitles = [newURLs, newTitles]
                changed = true
            }
        }

        if let fallbackLink, urlReplacements.isEmpty, droppedRawURLs.isEmpty {
            let matchesFallback =
                item.string(forType: .string) == fallbackLink.url.absoluteString
                || item.string(forType: Self.utf16PlainTextPasteboardType) == fallbackLink.url.absoluteString
            if matchesFallback {
                if let cleaned = core.linkToCopy(fallbackLink.url, title: fallbackLink.label).url?.absoluteString {
                    if cleaned != fallbackLink.url.absoluteString {
                        urlReplacements[fallbackLink.url.absoluteString] = cleaned
                        changed = true
                    }
                } else {
                    droppedRawURLs.insert(fallbackLink.url.absoluteString)
                    changed = true
                }
            }
        }

        guard changed else { return .none }

        let copy = NSPasteboardItem()
        for type in item.types {
            if Self.secondaryLinkPasteboardTypes.contains(type) {
                continue
            }
            if type == .URL {
                if let sanitizedURLValue {
                    copy.setString(sanitizedURLValue, forType: type)
                } else if let raw = item.string(forType: type), !droppedRawURLs.contains(raw) {
                    copy.setString(urlReplacements[raw] ?? raw, forType: type)
                }
                continue
            }
            if type == Self.webURLsWithTitlesPasteboardType {
                if let sanitizedURLsWithTitles,
                    let first = sanitizedURLsWithTitles.first as? [String],
                    !first.isEmpty
                {
                    copy.setPropertyList(sanitizedURLsWithTitles, forType: type)
                }
                continue
            }
            if type == .string || type == Self.utf16PlainTextPasteboardType {
                if let raw = item.string(forType: type) {
                    if droppedRawURLs.contains(raw) { continue }
                    copy.setString(urlReplacements[raw] ?? raw, forType: type)
                }
                continue
            }
            if type == .html, let rawHTML = item.string(forType: type) {
                if Self.htmlContainsExactURL(rawHTML, urls: droppedRawURLs) {
                    continue
                }
                let updatedHTML = Self.rewriteHTML(rawHTML, replacements: urlReplacements)
                copy.setString(updatedHTML, forType: type)
                continue
            }
            if let data = item.data(forType: type) {
                copy.setData(data, forType: type)
            }
        }
        return .some(copy.types.isEmpty ? nil : copy)
    }

    private func clonePasteboardItem(_ item: NSPasteboardItem) -> NSPasteboardItem {
        let copy = NSPasteboardItem()
        for type in item.types {
            if let data = item.data(forType: type) {
                copy.setData(data, forType: type)
            }
        }
        return copy
    }

    private static func parsedWebURL(_ string: String) -> URL? {
        guard
            let url = URL(string: string, encodingInvalidCharacters: false)
                ?? URL(dataRepresentation: Data(string.utf8), relativeTo: nil),
            ExternalWebLink.accepts(url)
        else { return nil }
        return url
    }

    private static func htmlEscaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
    }

    /// Replaces exact URL matches inside HTML `href` attribute values and exact
    /// element text nodes without modifying longer URLs that share the same prefix.
    static func rewriteHTML(_ html: String, replacements: [String: String]) -> String {
        guard !replacements.isEmpty else { return html }
        var lookup: [String: String] = [:]
        for (raw, cleaned) in replacements {
            lookup[raw] = cleaned
            lookup[htmlEscaped(raw)] = htmlEscaped(cleaned)
        }
        let withAttributes = replaceRegexMatches(
            in: html,
            regex: htmlHrefAttributeRegex
        ) { nsHTML, match in
            let valueRange = match.range(at: 3)
            let value = nsHTML.substring(with: valueRange)
            guard let replacement = lookup[value] else { return nil }
            let prefix = nsHTML.substring(with: match.range(at: 1))
            let quote = nsHTML.substring(with: match.range(at: 2))
            return prefix + quote + replacement + quote
        }
        return replaceRegexMatches(
            in: withAttributes,
            regex: htmlTextNodeRegex
        ) { nsHTML, match in
            let value = nsHTML.substring(with: match.range(at: 2))
            guard let replacement = lookup[value] else { return nil }
            let leading = nsHTML.substring(with: match.range(at: 1))
            let trailing = nsHTML.substring(with: match.range(at: 3))
            return leading + replacement + trailing
        }
    }

    /// Returns whether `html` contains any URL in `urls` as an exact `href`
    /// attribute value or exact element text node.
    static func htmlContainsExactURL(_ html: String, urls: Set<String>) -> Bool {
        guard !urls.isEmpty else { return false }
        var targets = Set<String>()
        for url in urls {
            targets.insert(url)
            targets.insert(htmlEscaped(url))
        }
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)
        for match in htmlHrefAttributeRegex.matches(in: html, range: fullRange) {
            if targets.contains(nsHTML.substring(with: match.range(at: 3))) {
                return true
            }
        }
        for match in htmlTextNodeRegex.matches(in: html, range: fullRange) {
            if targets.contains(nsHTML.substring(with: match.range(at: 2))) {
                return true
            }
        }
        return false
    }

    private static func replaceRegexMatches(
        in string: String,
        regex: NSRegularExpression,
        transform: (NSString, NSTextCheckingResult) -> String?
    ) -> String {
        let nsString = string as NSString
        let matches = regex.matches(in: string, range: NSRange(location: 0, length: nsString.length))
        guard !matches.isEmpty else { return string }
        let mutable = NSMutableString(string: string)
        for match in matches.reversed() {
            if let replacement = transform(nsString, match) {
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return mutable as String
    }
}

// WebKit's hover observer remains with its adapter. Other native engine views
// use the same host without inheriting WebKit-specific presentation work.
extension BrowserDesktopWebView: BrowserNativePageSurfaceLifecycle {
    /// A detached or backgrounded tab's web view leaves its window immediately
    /// instead of remaining hidden behind content with live IOSurface backing.
    var shouldKeepInWindowOnDismantle: Bool {
        guard let menuHost else { return false }
        guard let pool = menuHost.host,
            let context = menuHost.navigationContext,
            pool.presentationWindow === window
        else { return true }
        return pool.presentedTabIDs.contains(context.tabID)
    }

    func didAttach(to host: BrowserWebHostView) {
        if host.presentation == .presented {
            linkHover?.attach(to: host)
        }
    }
    func willDetach(from host: BrowserWebHostView) {
        linkHover?.detach(from: host)
        cancelBackSwipe()
    }

    func presentationDidChange(in host: BrowserWebHostView) {
        if host.presentation == .presented {
            linkHover?.attach(to: host)
        } else {
            linkHover?.detach(from: host)
            cancelBackSwipe()
        }
    }
}
