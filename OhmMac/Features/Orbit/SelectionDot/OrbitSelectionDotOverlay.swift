import AppKit
import Observation
import SwiftUI

/// Quiet selection dot for Orbit:
/// - Highlighting text triggers ZERO AI and ZERO popups: only a tiny 10 pt frosted glass dot
///   appears beside the trailing end of the selection.
/// - Ignore it to read, copy (`⌘C`), or deselect normally (0 AI spent, dot disappears immediately).
/// - Click the dot to open a compact bare caret right beside the passage. Nothing is sent until
///   you press Return (type a question + `⏎`, or press `⏎` on empty to quickly explain/check).
/// - Leaving the page keeps submitted work. Explicit discard removes the temporary thread.
@Observable
@MainActor
final class OrbitSelectionDotController {
    struct Anchor: Equatable {
        let exact: String
        let tabID: UUID
        let copiedLink: BrowserCopiedLink?
        let pageTitle: String?
        /// Normalized viewport coordinates (`0...1`) of the selection's trailing edge.
        let dotNormalizedX: Double
        let dotNormalizedY: Double
        /// Normalized right edge of the containing paragraph column for clean margin placement.
        let columnRightNormalized: Double
    }

    private(set) var anchor: Anchor?
    private(set) var isExpanded: Bool = false
    var draft: String = ""
    private(set) var activeThreadID: UUID?
    private weak var askStore: AskSessionStore?
    @ObservationIgnored private weak var previousResponder: NSResponder?
    @ObservationIgnored private weak var previousWindow: NSWindow?
    @ObservationIgnored private weak var cardTextField: NSTextField?
    private var unavailable = false

    func setCardTextField(_ field: NSTextField?) {
        cardTextField = field
    }
    var turn: BrowserAskTurn? { activeThreadID.flatMap { askStore?.thread($0)?.turns.last } }
    var isStreaming: Bool { turn?.state.isRunning == true }
    var answer: String {
        if unavailable { return String(localized: "No local agent available.") }
        guard let turn else { return "" }
        return turn.reply.isEmpty ? turn.state.failureMessage ?? "" : turn.reply
    }

    func showDot(anchor: Anchor) {
        if !isExpanded { self.anchor = anchor }
    }

    func hideDotIfCollapsed() {
        guard !isExpanded else { return }
        anchor = nil
    }

    func expandFromDot() {
        guard anchor != nil else { return }
        if !isExpanded, let win = NSApp.keyWindow {
            previousWindow = win
            let responder = win.firstResponder
            previousResponder = (responder as? NSTextView)?.delegate as? NSControl ?? responder
        }
        isExpanded = true
        draft = ""
    }

    func submit(ask: AskSessionStore?, spaceID: UUID?, sources: [BrowserAskPageContext.Source]? = nil) {
        guard let anchor else { return }
        let userText = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""

        unavailable = ask == nil
        guard let ask else { return }
        askStore = ask
        let pageContext = BrowserAskPageContext(
            selection: anchor.exact, link: anchor.copiedLink, title: anchor.pageTitle ?? "", tabID: anchor.tabID,
            spaceID: spaceID, sources: sources ?? turn?.attachedPage?.sources)
        if let existingID = activeThreadID, ask.thread(existingID) != nil {
            ask.send(userText.isEmpty ? "Explain that more simply." : userText, in: existingID, page: pageContext)
            return
        }
        let prompt = userText.isEmpty ? "Is this accurate?" : userText
        let thread = ask.startTask(
            prompt: prompt,
            page: pageContext,
            tabID: anchor.tabID,
            spaceID: spaceID,
            select: false
        )
        let label = (userText.isEmpty ? anchor.exact : userText).split(whereSeparator: \.isWhitespace).joined(
            separator: " ")
        ask.renameThread(thread.id, to: label.count > 60 ? String(label.prefix(59)) + "…" : label)
        activeThreadID = thread.id
    }

    /// Detach the inline observer without cancelling the underlying Ask turn.
    func promote() -> UUID? {
        let id = activeThreadID
        activeThreadID = nil
        isExpanded = false
        unavailable = false
        draft = ""
        anchor = nil
        previousResponder = nil
        previousWindow = nil
        cardTextField = nil
        return id
    }

    func dismiss() {
        // Closing via × or Esc is always safe: preserve any submitted conversation and only discard empty threads.
        restorePreviousResponder()
        if let id = promote(), askStore?.thread(id)?.turns.isEmpty == true {
            askStore?.deleteThread(id)
        }
    }

    private func restorePreviousResponder() {
        let prev = previousResponder
        let win = previousWindow
        let field = cardTextField
        previousResponder = nil
        previousWindow = nil
        cardTextField = nil

        guard let prev, let win, prev !== win,
            win.isKeyWindow,
            win.attachedSheet == nil,
            NSApp.modalWindow == nil
        else { return }
        if let prevView = prev as? NSView, prevView.window !== win { return }
        let current = win.firstResponder
        let focusIsInCardOrNil =
            current == nil
            || current === win
            || (field != nil && (current === field || current === field?.currentEditor()))
        guard focusIsInCardOrNil else { return }
        win.makeFirstResponder(prev)
    }
}

/// On-demand selection probe (zero persistent DOM listeners, zero mutation, zero idle cost).
@MainActor
enum OrbitSelectionProbe {
    struct Result: Sendable {
        let exact: String
        let dotNormalizedX: Double
        let dotNormalizedY: Double
        let columnRightNormalized: Double
    }

    static func probe(in page: BrowserPage) async -> Result? {
        let js = """
            return (() => {
              const ae = document.activeElement;
              const isEd = !!(ae && (ae.tagName === 'INPUT' || ae.tagName === 'TEXTAREA' || ae.isContentEditable));
              if (isEd) return null;
              const sel = window.getSelection();
              if (!sel || sel.rangeCount === 0) return null;
              const exact = sel.toString().trim().replace(/\\s+/g, ' ').slice(0, 600);
              if (exact.length < 2) return null;
              const range = sel.getRangeAt(0);
              const rects = range.getClientRects();
              const lastRect = rects.length > 0 ? rects[rects.length - 1] : range.getBoundingClientRect();
              const fullRect = range.getBoundingClientRect();
              const commonEl = range.commonAncestorContainer.nodeType === Node.ELEMENT_NODE
                ? range.commonAncestorContainer
                : range.commonAncestorContainer.parentElement;
              const block = commonEl?.closest('article, main, section, p, blockquote, li') || commonEl;
              const blockRect = block ? block.getBoundingClientRect() : fullRect;
              const vw = Math.max(1, window.innerWidth);
              const vh = Math.max(1, window.innerHeight);
              return {
                exact,
                dx: Math.min(0.96, Math.max(0.04, lastRect.right / vw)),
                dy: Math.min(0.92, Math.max(0.06, (lastRect.top + lastRect.height / 2) / vh)),
                colRight: Math.min(1, Math.max(0, Math.max(fullRect.right, blockRect.right) / vw))
              };
            })()
            """
        guard let res = await page.enginePage.evaluate(js, in: .agent, timeout: .milliseconds(800)),
            let json = res.json,
            let data = json.data(using: .utf8),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let exact = (dict["exact"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !exact.isEmpty
        else { return nil }

        return Result(
            exact: exact,
            dotNormalizedX: (dict["dx"] as? NSNumber)?.doubleValue ?? 0.55,
            dotNormalizedY: (dict["dy"] as? NSNumber)?.doubleValue ?? 0.35,
            columnRightNormalized: (dict["colRight"] as? NSNumber)?.doubleValue ?? 0.62
        )
    }
}

/// Renders either the quiet 10 pt selection bead (frosted halo, system-accent core, parked in the
/// right page margin) OR, after the user clicks it, a sleek bare caret card.
struct OrbitSelectionDotOverlay: View {
    let controller: OrbitSelectionDotController
    let ohm: OhmIntelligenceHost?
    let spaceID: UUID?
    let onOpenInDrawer: (UUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDotHovered = false
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @State private var checking = false
    @State private var stagedSources: [BrowserAskPageContext.Source] = []

    private func checkAgainst(_ anchor: OrbitSelectionDotController.Anchor) -> some View {
        Menu {
            ForEach(
                model?.browser.shownSpace?.tabs.models.compactMap {
                    $0.id == anchor.tabID ? nil : model?.askSource($0.id)
                } ?? []
            ) { source in
                let picked = stagedSources.contains { $0.id == source.id }
                Button {
                    if picked {
                        stagedSources.removeAll { $0.id == source.id }
                    } else if stagedSources.count < 5 {
                        stagedSources.append(source)
                    }
                } label: {
                    Label(source.title, systemImage: picked ? "checkmark" : "doc.text")
                }
            }
            if !stagedSources.isEmpty {
                Divider()
                Button("Clear tabs", systemImage: "xmark") { stagedSources = [] }
            }
        } label: {
            Label("Compare with open tabs", systemImage: "rectangle.on.rectangle").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(checking)
        .help("Stage open tabs to compare · press Return to send")
    }
    private struct PendingSelectionSubmit: Equatable {
        let prompt: String
        let selectionText: String
        let background: Bool
    }

    @State private var caretFocusRevision: Int = 0
    @State private var cardAnchor = CardAnchorBox()
    @State private var pendingSubmit: PendingSelectionSubmit? = nil

    var body: some View {
        ZStack {
            if let anchor = controller.anchor {
                GeometryReader { proxy in
                    let size = proxy.size
                    let point = Self.beadPosition(for: anchor, in: size)
                    let cardWidth = min(OrbitTokens.askDrawerWidth, max(1, size.width - 32))
                    let edge = anchor.dotNormalizedY * size.height
                    let below = size.height - edge >= min(280, size.height / 2)
                    let margin = anchor.columnRightNormalized * size.width + 12
                    let x =
                        margin + cardWidth + 16 <= size.width
                        ? margin : min(size.width - cardWidth - 16, max(16, anchor.dotNormalizedX * size.width - 24))
                    let popAnchor = UnitPoint(
                        x: min(1, max(0, (point.x - x) / cardWidth)),
                        y: below ? 0 : 1
                    )
                    let topInset = min(max(16, edge + 16), max(16, size.height - 160))
                    let bottomInset = max(0, min(size.height - 16, max(32, size.height - edge + 16)))

                    ZStack(alignment: .topLeading) {
                        ZStack(alignment: below ? .topLeading : .bottomLeading) {
                            if controller.isExpanded {
                                expandedCard(anchor: anchor, in: size, cardWidth: cardWidth, below: below)
                                    .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: popAnchor))
                            }
                        }
                        .frame(
                            maxWidth: .infinity, maxHeight: .infinity, alignment: below ? .topLeading : .bottomLeading
                        )
                        .padding(.leading, x)
                        .padding(.top, below ? topInset : 0)
                        .padding(.bottom, below ? 0 : bottomInset)

                        if !controller.isExpanded {
                            quietDot(anchor: anchor, at: point)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background {
                        OrbitSelectionDotDismissMonitor(
                            isExpanded: controller.isExpanded,
                            cardAnchor: cardAnchor,
                            onDismiss: {
                                if controller.isExpanded {
                                    pendingSubmit = nil
                                    controller.dismiss()
                                } else {
                                    controller.hideDotIfCollapsed()
                                }
                            }
                        )
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .animation(reduceMotion ? nil : OrbitTokens.morphSpring, value: controller.isExpanded)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Where the bead sits: in the right page margin just past the paragraph column when there is
    /// room (so it never covers selected text), otherwise just past the selection's trailing end.
    static func beadPosition(for anchor: OrbitSelectionDotController.Anchor, in size: CGSize) -> CGPoint {
        let marginX = anchor.columnRightNormalized * size.width + 14
        let trailingX = anchor.dotNormalizedX * size.width + 10
        let usesMargin = anchor.columnRightNormalized > 0 && marginX <= size.width - 20
        let x = min(size.width - 20, max(16, usesMargin ? max(marginX, trailingX) : trailingX))
        let y = min(size.height - 20, max(16, anchor.dotNormalizedY * size.height))
        return CGPoint(x: x, y: y)
    }

    private func quietDot(anchor: OrbitSelectionDotController.Anchor, at point: CGPoint) -> some View {
        Button {
            controller.expandFromDot()
            caretFocusRevision &+= 1
        } label: {
            // The selection dot is a bead: a Liquid Glass halo around a quiet system-accent core.
            ZStack {
                Circle()
                    .fill(Color.clear)
                    .frame(width: 18, height: 18)
                    .orbitGlassSurface(in: Circle(), interactive: true)
                    .overlay {
                        Circle().strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                    }
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 10, height: 10)
            }
            .orbitElevatedShadow(colorScheme: colorScheme, prominence: .pill)
            .scaleEffect(isDotHovered && !reduceMotion ? 1.15 : 1)
            .frame(width: 26, height: 26)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.selectorSpring) { isDotHovered = hovering }
        }
        .position(point)
        .accessibilityIdentifier("orbit-selection-dot")
        .accessibilityLabel("Ask about selection")
        .help("Ask about selection · Return to answer here, ⌘Return to run in background")
        .transition(.opacity)
    }

    private func expandedCard(
        anchor: OrbitSelectionDotController.Anchor, in size: CGSize, cardWidth: CGFloat, below: Bool
    ) -> some View {
        let edge = anchor.dotNormalizedY * size.height
        let available = max(120, (below ? size.height - edge : edge) - 48)
        let maxAnswerHeight = max(84, min(available - 64, 280))
        return VStack(alignment: .leading, spacing: 8) {
            if controller.answer.isEmpty {
                // Keep the selected text visible after focus moves into the composer and web highlight fades.
                HStack(spacing: 5) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Text(verbatim: anchor.exact)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                let answer = OrbitAskMarkdownView(
                    text: Self.streamingSafeMarkdown(controller.answer, isStreaming: controller.isStreaming),
                    bodyFont: .system(size: OrbitTokens.prose)
                )
                .lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .vertical) {
                    answer.fixedSize(horizontal: false, vertical: true)
                    ScrollView(showsIndicators: true) { answer.padding(.bottom, 6) }
                        .orbitScrollEdgeFade(top: 4, bottom: 12)
                }
                .frame(maxHeight: maxAnswerHeight, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !stagedSources.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(stagedSources) { source in
                            Button {
                                stagedSources.removeAll { $0.id == source.id }
                            } label: {
                                Label(source.title, systemImage: "xmark.circle").lineLimit(1).frame(maxWidth: 150)
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("Remove from comparison")
                        }
                    }
                }
            } else if let source = controller.turn?.attachedPage?.sources?.first {
                Label(source.title, systemImage: "text.quote").font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                OrbitPaletteTextField(
                    text: Binding(
                        get: { controller.draft },
                        set: { newValue in
                            if newValue != controller.draft {
                                pendingSubmit = nil
                            }
                            controller.draft = newValue
                        }
                    ),
                    placeholder: controller.answer.isEmpty ? "Ask about this…" : "Follow up…",
                    focusRevision: caretFocusRevision, selectAllOnFocus: false,
                    onReturn: { flags in
                        let background = flags.contains(.command)
                        if checking {
                            pendingSubmit = PendingSelectionSubmit(
                                prompt: controller.draft,
                                selectionText: anchor.exact,
                                background: background
                            )
                            return
                        }
                        submitSelection(anchor: anchor, background: background)
                    },
                    onEscape: {
                        pendingSubmit = nil
                        stagedSources = []
                        controller.dismiss()
                    },
                    onFieldChange: { field in
                        controller.setCardTextField(field)
                    }
                )
                .frame(height: 20)

                if controller.activeThreadID == nil { checkAgainst(anchor) }
                if checking || controller.isStreaming {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.72)
                        .accessibilityIdentifier("orbit-selection-dot-streaming")
                }

                if controller.activeThreadID != nil {
                    Button("Open in Side", systemImage: "sidebar.right") {
                        if let id = controller.promote() { onOpenInDrawer(id) }
                    }.labelStyle(.iconOnly).buttonStyle(.plain).help("Open in Side")
                }
                Button {
                    pendingSubmit = nil
                    stagedSources = []
                    controller.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .help("Close (Esc)")
            }
        }
        .padding(12)
        .frame(width: cardWidth)
        .background {
            OrbitSelectionDotCardAnchorView { view in
                cardAnchor.view = view
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .orbitGlassSurface(
            in: RoundedRectangle(cornerRadius: OrbitTokens.peekCornerRadius, style: .continuous)
        )
        .orbitHairlineRim(cornerRadius: OrbitTokens.peekCornerRadius)
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .popover)
        .onAppear {
            pendingSubmit = nil
            stagedSources = []
            caretFocusRevision &+= 1
        }
        .onChange(of: controller.draft) { _, newDraft in
            if let pending = pendingSubmit, pending.prompt != newDraft {
                pendingSubmit = nil
            }
        }
        .onChange(of: controller.anchor?.exact) { _, newSelection in
            if let pending = pendingSubmit, pending.selectionText != newSelection {
                pendingSubmit = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-selection-dot-card")
        .accessibilityValue(controller.isStreaming ? "streaming" : "ready")
    }

    private func submitSelection(anchor: OrbitSelectionDotController.Anchor, background: Bool) {
        let picks = stagedSources
        guard !picks.isEmpty else {
            pendingSubmit = nil
            controller.submit(ask: ohm?.activate().ask, spaceID: spaceID)
            if background, controller.activeThreadID != nil { _ = controller.promote() }
            return
        }
        guard let model else { return }
        checking = true
        let draft = controller.draft
        let selectionText = anchor.exact
        Task { @MainActor in
            let sources = await model.readSources(picks)
            checking = false
            let pending = pendingSubmit
            pendingSubmit = nil
            guard controller.anchor == anchor, controller.isExpanded,
                model.browser.shownTab?.id == anchor.tabID
            else { return }
            let validPending = pending.flatMap { candidate in
                candidate.prompt == controller.draft && candidate.selectionText == selectionText
                    ? candidate : nil
            }
            if controller.draft != draft {
                if let validPending {
                    submitSelection(anchor: anchor, background: validPending.background)
                }
                return
            }
            guard let sources else {
                model.chrome.showNotice(.failure(String(localized: "A tab changed or is unavailable.")))
                return
            }
            stagedSources = []
            controller.submit(ask: ohm?.activate().ask, spaceID: spaceID, sources: sources)
            if background || validPending?.background == true, controller.activeThreadID != nil {
                _ = controller.promote()
            }
        }
    }

    /// Trims any trailing unclosed `$$...`, `\[...`, or `$...` math tail while streaming so
    /// raw LaTeX source never flashes before the closing delimiter arrives.
    private static func streamingSafeMarkdown(_ text: String, isStreaming: Bool) -> String {
        guard isStreaming else { return text }
        var out = text
        // Hide unclosed display `$$`
        let ddParts = out.components(separatedBy: "$$")
        if ddParts.count > 1 && ddParts.count % 2 == 0 {
            out = ddParts.dropLast().joined(separator: "$$")
        }
        // Hide unclosed `\[`
        if let open = out.range(of: "\\[", options: .backwards),
            out.range(of: "\\]", range: open.upperBound..<out.endIndex) == nil
        {
            out = String(out[..<open.lowerBound])
        }
        // Hide unclosed inline `$` on the trailing line
        if let nl = out.lastIndex(of: "\n") {
            let tail = String(out[out.index(after: nl)...])
            let dollarCount = tail.filter { $0 == "$" }.count
            if dollarCount % 2 == 1, let lastDollar = tail.lastIndex(of: "$") {
                out = String(out[...nl]) + String(tail[..<lastDollar])
            }
        } else {
            let dollarCount = out.filter { $0 == "$" }.count
            if dollarCount % 2 == 1, let lastDollar = out.lastIndex(of: "$") {
                out = String(out[..<lastDollar])
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Lightweight local AppKit monitor that probes text selection ONLY after a mouse drag/double-click ends
/// (zero background polling, zero AI on highlight, cleanly dismisses on Esc or outside click).
struct OrbitSelectionDotMonitor: NSViewRepresentable {
    let isPalettePresented: Bool
    let isDotExpanded: Bool
    let onMouseUpInWebContent: () -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stop()
    }

    private func update(_ view: MonitorView) {
        view.isPalettePresented = isPalettePresented
        view.isDotExpanded = isDotExpanded
        view.onMouseUpInWebContent = onMouseUpInWebContent
        view.onEscape = onEscape
    }

    @MainActor
    final class MonitorView: NSView {
        var isPalettePresented = false
        var isDotExpanded = false
        var onMouseUpInWebContent: (() -> Void)?
        var onEscape: (() -> Void)?

        private var mouseDownPoint: CGPoint?
        private var mouseDownInWebPane = false
        private var monitors: [Any] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }

            if let downMon = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
                guard let self, let win = self.window, event.window === win else { return event }
                self.mouseDownPoint = event.locationInWindow
                self.mouseDownInWebPane = OrbitSelectionDotPaneRegistry.contains(event.locationInWindow, in: win)
                return event
            } {
                monitors.append(downMon)
            }

            if let upMon = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
                guard let self, let win = self.window, event.window === win, !self.isPalettePresented else {
                    return event
                }
                let upPt = event.locationInWindow
                let downPt = self.mouseDownPoint
                let downInPane = self.mouseDownInWebPane
                self.mouseDownPoint = nil
                self.mouseDownInWebPane = false
                let inWebPane =
                    OrbitSelectionDotPaneRegistry.contains(upPt, in: win)
                    && (downPt != nil ? downInPane : true)
                if inWebPane {
                    let dragged = downPt.map { hypot($0.x - upPt.x, $0.y - upPt.y) > 4 } ?? false
                    let isMultiClick = event.clickCount >= 2
                    if dragged || isMultiClick || !self.isDotExpanded {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                            self?.onMouseUpInWebContent?()
                        }
                    }
                }
                return event
            } {
                monitors.append(upMon)
            }

            if let keyMon = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                guard let self, let win = self.window, event.window === win, win.isKeyWindow,
                    win.attachedSheet == nil, NSApp.modalWindow == nil,
                    !self.isPalettePresented, self.isDotExpanded,
                    event.keyCode == 53,
                    event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                        .subtracting([.capsLock, .numericPad, .function]).isEmpty,
                    (win.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
                else { return event }
                self.onEscape?()
                return nil
            } {
                monitors.append(keyMon)
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        func stop() {
            for m in monitors { NSEvent.removeMonitor(m) }
            monitors.removeAll()
        }
    }
}

/// Registers a visible web pane's bounds for passive selection-dot mouse-up hit testing.
struct OrbitSelectionDotPaneAnchor: View {
    let nativeView: NSView?

    init(nativeView: NSView? = nil) {
        self.nativeView = nativeView
    }

    var body: some View {
        OrbitSelectionDotPaneAnchorView(nativeView: nativeView)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@MainActor
private enum OrbitSelectionDotPaneRegistry {
    private final class WeakViewBox {
        weak var view: NSView?
        weak var nativeView: NSView?
        init(_ view: NSView, nativeView: NSView?) {
            self.view = view
            self.nativeView = nativeView
        }
    }

    private static var views: [ObjectIdentifier: [WeakViewBox]] = [:]

    static func register(_ view: NSView, nativeView: NSView?, in window: NSWindow?) {
        guard let window else { return }
        let key = ObjectIdentifier(window)
        var list = (views[key] ?? []).filter { $0.view != nil }
        if let existing = list.first(where: { $0.view === view }) {
            existing.nativeView = nativeView
        } else {
            list.append(WeakViewBox(view, nativeView: nativeView))
        }
        views[key] = list
    }

    static func unregister(_ view: NSView, from window: NSWindow?) {
        guard let window else { return }
        let key = ObjectIdentifier(window)
        guard let existing = views[key] else { return }
        let remaining = existing.filter { $0.view != nil && $0.view !== view }
        if remaining.isEmpty {
            views.removeValue(forKey: key)
        } else {
            views[key] = remaining
        }
    }

    static func contains(_ point: NSPoint, in window: NSWindow) -> Bool {
        let key = ObjectIdentifier(window)
        guard let existing = views[key] else { return false }
        let alive = existing.filter { $0.view != nil }
        if alive.isEmpty {
            views.removeValue(forKey: key)
            return false
        }
        if alive.count != existing.count {
            views[key] = alive
        }

        guard let contentView = window.contentView else { return false }
        let hitPoint = contentView.superview?.convert(point, from: nil) ?? point
        guard let hitView = contentView.hitTest(hitPoint) else { return false }

        for box in alive {
            guard let paneView = box.view,
                paneView.window === window,
                !paneView.isHiddenOrHasHiddenAncestor,
                !paneView.bounds.isEmpty
            else { continue }
            let paneFrame = paneView.convert(paneView.bounds, to: nil)
            guard paneFrame.contains(point) else { continue }
            if hitView.isDescendant(of: paneView) {
                return true
            }
            if let nativeView = box.nativeView, hitView.isDescendant(of: nativeView) {
                return true
            }
        }
        return false
    }
}

private struct OrbitSelectionDotPaneAnchorView: NSViewRepresentable {
    let nativeView: NSView?

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.nativeView = nativeView
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.nativeView = nativeView
        nsView.syncRegistration()
    }

    static func dismantleNSView(_ nsView: AnchorView, coordinator: ()) {
        nsView.unregister()
    }

    @MainActor
    final class AnchorView: NSView {
        weak var nativeView: NSView?
        private weak var registeredWindow: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if let registeredWindow, registeredWindow !== newWindow {
                OrbitSelectionDotPaneRegistry.unregister(self, from: registeredWindow)
                self.registeredWindow = nil
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncRegistration()
        }

        func syncRegistration() {
            if let registeredWindow, registeredWindow !== window {
                OrbitSelectionDotPaneRegistry.unregister(self, from: registeredWindow)
                self.registeredWindow = nil
            }
            if let window {
                OrbitSelectionDotPaneRegistry.register(self, nativeView: nativeView, in: window)
                registeredWindow = window
            }
        }

        func unregister() {
            OrbitSelectionDotPaneRegistry.unregister(self, from: registeredWindow ?? window)
            registeredWindow = nil
        }
    }
}

@MainActor
private final class CardAnchorBox {
    weak var view: NSView?
}

private struct OrbitSelectionDotCardAnchorView: NSViewRepresentable {
    let onAttach: @MainActor (NSView) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        onAttach(view)
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        onAttach(nsView)
    }

    @MainActor
    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Window-scoped passive monitor attached only while the Selection Dot or expanded card is visible.
private struct OrbitSelectionDotDismissMonitor: NSViewRepresentable {
    let isExpanded: Bool
    let cardAnchor: CardAnchorBox
    let onDismiss: @MainActor () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stop()
    }

    private func update(_ view: MonitorView) {
        view.isExpanded = isExpanded
        view.cardAnchor = cardAnchor
        view.onDismiss = onDismiss
        view.syncMonitor()
    }

    @MainActor
    final class MonitorView: NSView {
        var isExpanded = false
        var cardAnchor: CardAnchorBox?
        var onDismiss: @MainActor () -> Void = {}
        private var monitor: Any?
        private var tracksClicks = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stop() }
            super.viewWillMove(toWindow: newWindow)
        }

        func syncMonitor() {
            guard window != nil else {
                stop()
                return
            }
            if monitor != nil && tracksClicks == isExpanded { return }
            stop()
            tracksClicks = isExpanded
            let mask: NSEvent.EventTypeMask = isExpanded ? [.leftMouseDown] : [.scrollWheel]
            monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                let type = event.type
                if type == .scrollWheel {
                    guard event.momentumPhase.isEmpty else { return event }
                }
                let windowNumber = event.windowNumber
                let location = event.locationInWindow
                let scrolled =
                    type == .scrollWheel
                    && (abs(event.scrollingDeltaY) > 0.5 || abs(event.scrollingDeltaX) > 0.5)
                MainActor.assumeIsolated {
                    self?.handle(type: type, windowNumber: windowNumber, location: location, scrolled: scrolled)
                }
                return event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(type: NSEvent.EventType, windowNumber: Int, location: CGPoint, scrolled: Bool) {
            guard let win = window, win.windowNumber == windowNumber,
                win.attachedSheet == nil, NSApp.modalWindow == nil
            else { return }
            let wasExpanded = isExpanded
            if wasExpanded {
                guard type == .leftMouseDown,
                    let card = cardAnchor?.view, card.window === win, !card.bounds.isEmpty,
                    !card.convert(card.bounds, to: nil).contains(location)
                else { return }
            } else {
                guard type == .scrollWheel, scrolled else { return }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.monitor != nil, self.isExpanded == wasExpanded else { return }
                self.onDismiss()
            }
        }
    }
}
