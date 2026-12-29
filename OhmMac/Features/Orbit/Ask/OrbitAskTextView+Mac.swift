import AppKit
import OhmCore
import QuickLookUI
import SwiftUI

typealias OrbitAskPlatformTextView = NSTextView
typealias OrbitPlatformColor = NSColor
typealias OrbitPlatformFont = NSFont
typealias OrbitPlatformView = NSView

extension OrbitAskText: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let text = OrbitAskTextView(shape: shape)
        return shape.isBox ? OrbitAskTextScroller(text) : text
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let text = Self.text(in: view) else { return }
        update(text, in: context.environment)
        text.takeHost(context.environment[BrowserRootModel.self])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        Self.text(in: nsView).flatMap { size(of: $0, in: proposal) }
    }

    @MainActor
    private static func text(in view: NSView) -> OrbitAskTextView? {
        view as? OrbitAskTextView ?? (view as? NSScrollView)?.documentView as? OrbitAskTextView
    }
}

extension OrbitAskTextView {
    // MARK: - Types

    private final class Host {
        weak var model: BrowserRootModel?
        init(_ model: BrowserRootModel?) { self.model = model }
    }

    // MARK: - Static Variables

    private static var hostKey: UInt8 = 0

    // MARK: - Actions

    /// Takes the window the text is in, beside whose tab its links can open.
    func takeHost(_ model: BrowserRootModel?) {
        guard model !== (objc_getAssociatedObject(self, &Self.hostKey) as? Host)?.model else { return }
        objc_setAssociatedObject(self, &Self.hostKey, Host(model), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Opens `link` beside the tab shown, or nil where it can't.
    private func splitAction(for link: URL) -> OrbitAskTextAction? {
        guard ExternalWebLink.accepts(link),
            let browser = (objc_getAssociatedObject(self, &Self.hostKey) as? Host)?.model?.browser,
            let space = browser.shownSpace, let shown = browser.shownTab,
            browser.canOpenLinkInSplit(joining: shown.id, matching: .init(space: space))
        else { return nil }
        return OrbitAskTextAction(title: String(localized: "Open in Split View"), symbol: "rectangle.split.2x1") {
            [weak browser] in
            browser?.openLinkInSplit(url: link, joining: shown.id, matching: .init(space: space))
        }
    }

    func configure() {
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        isRichText = true
        usesFontPanel = false
        writingToolsBehavior = .none
        linkTextAttributes = [.cursor: NSCursor.pointingHand]
        isAutomaticLinkDetectionEnabled = false
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryClick)
        delegate = self
        let isBox = shape.isBox
        container.widthTracksTextView = false
        isVerticallyResizable = isBox
        isHorizontallyResizable = !shape.wraps
        maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        autoresizingMask = isBox && shape.wraps ? [.width] : []
    }

    /// Tab goes from control to control, past what can only be read.
    override var canBecomeKeyView: Bool { false }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fitContainer()
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, .rtf] }

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let range = selectedRange()
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return false }
        switch type {
        case .string:
            return pasteboard.setString(
                quoting?.copiedWords(in: self) ?? sanitizedPlainText(in: range), forType: .string)
        case .rtf:
            let sanitized = sanitizedSelection(in: range)
            guard
                let data = try? sanitized.data(
                    from: NSRange(location: 0, length: sanitized.length),
                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            else { return false }
            return pasteboard.setData(data, forType: .rtf)
        default:
            return super.writeSelection(to: pasteboard, type: type)
        }
    }

    private func fileMenu(for mark: OrbitAskFileMark, url: URL, at point: NSPoint) -> NSMenu? {
        let resolved =
            mark.fileURL
            ?? fileLinkActions?.workspacePath.flatMap { ChatFileLink.resolve(mark.link.path, in: $0) }.map {
                URL(filePath: $0).standardizedFileURL
            }
            ?? URL(filePath: mark.link.path).standardizedFileURL
        let isRemote = fileLinkActions?.isRemote ?? mark.isRemote
        let workspacePath = fileLinkActions?.workspacePath
        let actions = OrbitAskEditorStore.FileMenuActions(
            openInTab: fileLinkActions?.openInTab.map { handler in { handler(mark.link, url) } },
            quickLook: { [weak self] in
                if let fileLinkActions = self?.fileLinkActions {
                    fileLinkActions.quickLook(mark.link, url)
                } else {
                    self?.openURL?(url)
                }
            },
            showChanges: nil,
            share: { [weak self] shareURL in
                guard let self else { return }
                let rect = NSRect(origin: point, size: NSSize(width: 1, height: 1))
                NSSharingServicePicker(items: [shareURL]).show(relativeTo: rect, of: self, preferredEdge: .minY)
            })
        return OrbitAskEditorStore.shared.fileContextMenu(
            for: resolved, link: mark.link, workspacePath: workspacePath, isRemote: isRemote, actions: actions)
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let (mark, url, _) = fileLink(at: point), let menu = fileMenu(for: mark, url: url, at: point) {
            OrbitAskLinkCard.shared.hide()
            quoting?.hideOffer()
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        super.rightMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let (mark, url, _) = fileLink(at: point), let menu = fileMenu(for: mark, url: url, at: point) {
            OrbitAskLinkCard.shared.hide()
            quoting?.hideOffer()
            return menu
        }
        let menu = super.menu(for: event)
        // Nothing here is edited, and the system's own Copy Link would hand out an address with its trackers.
        for item in menu?.items ?? [] where item.isForEditing || item.does("opyLink") { menu?.removeItem(item) }
        quoting?.hideOffer()
        let quote = OrbitAskTextAction(title: String(localized: "Quote"), symbol: "text.quote") { [weak self] in
            self.map { $0.quoting?.quote(from: $0) }
        }
        OrbitAskLinkCard.shared.hide()
        let split = link(at: point).flatMap { splitAction(for: $0.url) }
        let own = [split].compactMap(\.self) + (quoting?.canQuote(in: self) == true ? [quote] : []) + actions
        for (index, action) in own.enumerated() {
            let item = NSMenuItem(title: action.title, action: #selector(act), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
            item.target = self
            item.representedObject = action
            menu?.insertItem(item, at: index)
        }
        if !own.isEmpty { menu?.insertItem(.separator(), at: own.count) }
        return menu
    }

    @objc private func act(_ item: NSMenuItem) { (item.representedObject as? OrbitAskTextAction)?.perform() }

    // MARK: - Actions - Selecting

    /// Where it is in the window, counted from the top.
    var place: CGRect {
        let rect = convert(bounds, to: nil)
        return CGRect(x: rect.minX, y: -rect.maxY, width: rect.width, height: rect.height)
    }
    var shownRect: CGRect { visibleRect }
    var ownSelection: NSRange? { selectedRange() }

    func deselect() { if selectedRange().length > 0 { setSelectedRange(NSRange(location: 0, length: 0)) } }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        OrbitAskLinkCard.shared.point(at: convert(event.locationInWindow, from: nil), in: self)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        OrbitAskLinkCard.shared.point(at: nil, in: self)
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { OrbitAskLinkCard.shared.point(at: nil, in: self) }
    }

    override func scrollWheel(with event: NSEvent) {
        OrbitAskLinkCard.shared.hide()
        super.scrollWheel(with: event)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { false }

    override func quickLook(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let (url, _) = link(at: point) {
            OrbitAskLinkCard.shared.hide()
            openURL?(url)
            return
        }
        super.quickLook(with: event)
    }

    override func quickLookPreviewItems(_ sender: Any?) {
        let range = selectedRange()
        if range.length > 0, NSMaxRange(range) <= storage.length {
            var hasLink = false
            storage.enumerateAttribute(.link, in: range) { value, _, stop in
                if value != nil {
                    hasLink = true
                    stop.pointee = true
                }
            }
            if hasLink { return }
        }
        super.quickLookPreviewItems(sender)
    }

    override func mouseDown(with event: NSEvent) {
        OrbitAskLinkCard.shared.hide()
        let startPoint = convert(event.locationInWindow, from: nil)
        if let (mark, url, _) = fileLink(at: startPoint) {
            // Ctrl-click behaves as right-click without selecting text.
            if event.modifierFlags.contains(.control), let menu = fileMenu(for: mark, url: url, at: startPoint) {
                quoting?.hideOffer()
                NSMenu.popUpContextMenu(menu, with: event, for: self)
                return
            }
            let dragURL = mark.fileURL.flatMap {
                !mark.isRemote && FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) ? $0 : nil
            }
            let isOptionClick = event.modifierFlags.contains(.option)
            guard let window else {
                openFile(mark.link, url: url, prefersQuickLook: isOptionClick)
                return
            }
            var didDrag = false
            window.trackEvents(
                matching: [.leftMouseDragged, .leftMouseUp],
                timeout: NSEvent.foreverDuration,
                mode: .eventTracking
            ) { next, stop in
                guard let next else {
                    stop.pointee = true
                    return
                }
                switch next.type {
                case .leftMouseDragged:
                    let current = self.convert(next.locationInWindow, from: nil)
                    if let dragURL, hypot(current.x - startPoint.x, current.y - startPoint.y) >= 4 {
                        didDrag = true
                        stop.pointee = true
                        let item = NSDraggingItem(pasteboardWriter: dragURL as NSURL)
                        let icon = OrbitAskEditorStore.shared.icon(
                            forFileAt: dragURL.path(percentEncoded: false), size: 24)
                        item.setDraggingFrame(
                            NSRect(x: current.x - 12, y: current.y - 12, width: 24, height: 24),
                            contents: icon)
                        self.beginDraggingSession(with: [item], event: event, source: self)
                    }
                case .leftMouseUp:
                    stop.pointee = true
                    if !didDrag {
                        self.openFile(
                            mark.link, url: url,
                            prefersQuickLook: isOptionClick || next.modifierFlags.contains(.option))
                    }
                default:
                    break
                }
            }
            return
        }
        press = event.locationInWindow
        wasScrolled = true
        quoting?.begin(in: self)
        // Comes back once the button is up.
        super.mouseDown(with: event)
        guard let press, let window else { return }
        let end = window.mouseLocationOutsideOfEventStream
        self.press = nil
        let isLevel = abs(end.y - press.y) < 6
        quoting?.settle(in: self, isBackward: isLevel ? end.x < press.x : end.y > press.y)
    }

    private func openFile(_ link: ChatFileLink, url: URL, prefersQuickLook: Bool) {
        if let fileLinkActions {
            fileLinkActions.open(link, url, prefersQuickLook)
        } else {
            openURL?(url)
        }
    }

    override func setSelectedRanges(
        _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool
    ) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard let quoting else { return }
        if press != nil, let point = window?.mouseLocationOutsideOfEventStream {
            quoting.extend(from: self, to: CGPoint(x: point.x, y: -point.y))
        } else if window?.firstResponder === self, NSApp.currentEvent?.type == .keyDown {
            quoting.settle(in: self, isBackward: false)
        }
    }

    override func keyDown(with event: NSEvent) {
        // Tab goes on to what the selection offers, and Return takes it.
        guard let quoting, quoting.picked != nil else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .tab: quoting.isAimed.toggle()
        case .carriageReturn where quoting.isAimed: quoting.quote(from: self)
        default: super.keyDown(with: event)
        }
    }

    func redraw() { needsDisplay = true }
    func reveal(_ rect: CGRect) {
        wasScrolled = true
        scrollToVisible(rect)
    }

    /// Scrolls the chat until `rect` is near its top, `margin` below it or with what came before it still in view.
    func bring(_ rect: CGRect, below margin: CGFloat?, animated: Bool) {
        if scroller != nil { reveal(rect) }
        guard let chat = (scroller ?? self).superview?.enclosingScrollView, let content = chat.documentView else {
            return
        }
        let clip = chat.contentView
        let top = content.convert(rect, from: self).minY - (margin ?? min(120, clip.bounds.height / 3))
        let insets = chat.contentInsets
        let last = content.frame.height - clip.bounds.height + insets.bottom
        let origin = CGPoint(x: clip.bounds.minX, y: max(-insets.top, min(top, last)))
        // From far away only the last bit is a movement, since nothing between is there to see.
        let way = origin.y - clip.bounds.minY
        if animated, abs(way) > 2 * clip.bounds.height {
            clip.setBoundsOrigin(CGPoint(x: origin.x, y: origin.y - copysign(clip.bounds.height / 2, way)))
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? 0.35 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            clip.animator().setBoundsOrigin(origin)
        }
        chat.reflectScrolledClipView(clip)
    }

    private var scroller: OrbitAskTextScroller? { enclosingScrollView as? OrbitAskTextScroller }

    func textChanged() {
        guard let scroller, followsEnd, isAtEnd else { return tellCut() }
        scroller.layoutSubtreeIfNeeded()
        scrollToEndOfDocument(nil)
        tellCut()
    }

    private var below: CGFloat { frame.height - (scroller?.contentView.bounds.maxY ?? frame.height) }

    /// Says which ends the box cuts off, once the person or the text moved it.
    func tellCut() {
        guard let onCut, let clip = scroller?.contentView else { return }
        onCut(.init(above: clip.bounds.minY > 1, below: below > 1))
    }

    /// Only the person leaves the end, or comes back to it.
    func personScrolled() { (wasScrolled, isAtEnd) = (true, below <= 8) }

    /// Keeps a box where it opened, at its end or its start, as it gets its size, until the person scrolls it.
    func settle() {
        if followsEnd, isAtEnd { scrollToEndOfDocument(nil) } else if !wasScrolled { scroll(.zero) }
        tellCut()
    }

    override func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        if session.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: nil) {
            return .copy
        }
        return super.draggingSession(session, sourceOperationMaskFor: context)
    }
}

extension OrbitAskTextView: NSTextViewDelegate {
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at index: Int) -> Bool {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return false }
        if index < storage.length,
            let mark = storage.attribute(.orbitFile, at: index, effectiveRange: nil) as? OrbitAskFileMark
        {
            openFile(mark.link, url: url, prefersQuickLook: NSEvent.modifierFlags.contains(.option))
            return true
        }
        openURL?(url)
        return true
    }

    /// Shows the full path on hover for file references; web links use the hover card instead.
    func textView(
        _ textView: NSTextView, willDisplayToolTip tooltip: String, forCharacterAt characterIndex: Int
    ) -> String? {
        guard characterIndex < storage.length,
            let mark = storage.attribute(.orbitFile, at: characterIndex, effectiveRange: nil) as? OrbitAskFileMark
        else { return nil }
        return mark.tooltip
    }
}

extension NSMenuItem {
    fileprivate func does(_ name: String) -> Bool {
        action.map { NSStringFromSelector($0).contains(name) } == true
    }

    /// Whether the system offers it to change text.
    fileprivate var isForEditing: Bool {
        ["cut:", "paste", "uickLook"].contains(where: does)
            || submenu?.items.contains { item in
                ["FontPanel", "GuessPanel", "SubstitutionsPanel"].contains(where: item.does)
            } == true
    }
}

/// A box of text that scrolls. A gesture it has no use for goes to the chat around it, so the chat never sticks.
final class OrbitAskTextScroller: NSScrollView {
    // MARK: - Variables

    private let text: OrbitAskTextView
    private var isPassingOn = false

    // MARK: - Initializers

    init(_ text: OrbitAskTextView) {
        self.text = text
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = !text.shape.wraps
        autohidesScrollers = true
        scrollerStyle = .overlay
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        documentView = text
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolledLive), name: NSScrollView.didLiveScrollNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // MARK: - Actions

    @objc private func moved() {
        // The system scrolls to where a text was as it gets narrower. Only the person, or a place gone to, moves it.
        if !text.wasScrolled, contentView.bounds.minX > 0 {
            contentView.scroll(to: NSPoint(x: 0, y: contentView.bounds.minY))
        }
        text.tellCut()
    }
    @objc private func scrolledLive() { text.personScrolled() }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        let target = contentSize
        if text.minSize != target { text.minSize = target }
        text.settle()
    }

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) {
            isPassingOn = !canScroll(event)
        }
        guard !isPassingOn else {
            nextResponder?.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
        text.personScrolled()
    }

    private func canScroll(_ event: NSEvent) -> Bool {
        let seen = contentView.bounds
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            return event.scrollingDeltaX > 0 ? seen.minX > 0.5 : seen.maxX < text.frame.width - 0.5
        }
        return event.scrollingDeltaY > 0 ? seen.minY > 0.5 : seen.maxY < text.frame.height - 0.5
    }
}

extension OrbitAskSpace: NSViewRepresentable {
    func makeNSView(context: Context) -> OrbitAskSpaceView { make() }
    func updateNSView(_ view: OrbitAskSpaceView, context: Context) {}
}

extension OrbitAskSpaceView {
    /// Ticks with the display.
    static func clock(target: Any, selector: Selector) -> CADisplayLink? {
        NSScreen.main?.displayLink(target: target, selector: selector)
    }
}
