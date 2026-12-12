import AppKit
import Observation
import SwiftUI

/// Quiet, Aside-simple selection dot for Orbit:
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
    private var unavailable = false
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
            sources: sources ?? turn?.attachedPage?.sources)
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
        return id
    }

    func dismiss() {
        if let id = promote() { askStore?.deleteThread(id) }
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

/// Renders either the quiet 10 pt frosted selection dot OR, after the user clicks it, a sleek bare caret card.
struct OrbitSelectionDotOverlay: View {
    let controller: OrbitSelectionDotController
    let ohm: OhmIntelligenceHost?
    let spaceID: UUID?
    let onOpenInSplit: (UUID) -> Void
    let onOpenInTab: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDotHovered = false
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @State private var checking = false

    private func checkAgainst(_ anchor: OrbitSelectionDotController.Anchor) -> some View {
        Menu {
            ForEach(
                model?.browser.shownSpace?.tabs.models.compactMap {
                    $0.id == anchor.tabID ? nil : model?.askSource($0.id)
                } ?? []
            ) { source in
                Button(source.title, systemImage: "doc.text") {
                    guard let model, !checking else { return }
                    checking = true
                    let draft = controller.draft
                    Task { @MainActor in
                        defer { checking = false }
                        let sources = await model.readSources([source])
                        guard controller.anchor == anchor, controller.draft == draft, controller.isExpanded,
                            model.browser.shownTab?.id == anchor.tabID
                        else { return }
                        guard let sources else {
                            model.chrome.showNotice(.failure(String(localized: "That tab changed or is unavailable.")))
                            return
                        }
                        controller.submit(ask: ohm?.activate().ask, spaceID: spaceID, sources: sources)
                    }
                }
            }
        } label: {
            Label("Check against another tab", systemImage: "rectangle.on.rectangle").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).fixedSize().disabled(checking).help("Check against another tab")
    }
    @State private var caretFocusRevision: Int = 0

    private var primaryInk: Color { OrbitTokens.primaryInk(for: colorScheme) }
    private var secondaryInk: Color { OrbitTokens.secondaryInk(for: colorScheme) }
    private var hairline: Color { OrbitTokens.hairlineDivider(for: colorScheme) }

    var body: some View {
        if let anchor = controller.anchor {
            GeometryReader { proxy in
                if controller.isExpanded {
                    expandedCard(anchor: anchor, in: proxy.size)
                } else {
                    quietDot(anchor: anchor, in: proxy.size)
                }
            }
            .animation(
                controller.isExpanded ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring,
                value: controller.isExpanded
            )
            .animation(
                .spring(duration: 0.26, bounce: 0.30),
                value: controller.anchor?.exact
            )
        }
    }

    private func quietDot(anchor: OrbitSelectionDotController.Anchor, in size: CGSize) -> some View {
        let x = min(size.width - 20, max(16, anchor.dotNormalizedX * size.width + 10))
        let y = min(size.height - 20, max(16, anchor.dotNormalizedY * size.height - 12))
        let diameter: CGFloat = isDotHovered ? 21 : 18

        return Button {
            controller.expandFromDot()
            caretFocusRevision &+= 1
        } label: {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.30, green: 0.56, blue: 1.0),
                                Color(red: 0.43, green: 0.38, blue: 0.98),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        Image(systemName: "sparkle")
                            .font(.system(size: isDotHovered ? 10 : 8.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .overlay {
                        Circle()
                            .strokeBorder(Color.white.opacity(0.95), lineWidth: 1.5)
                    }
                    .frame(width: diameter, height: diameter)
                    .shadow(color: Color.black.opacity(0.45), radius: 6, y: 2)
                    .shadow(color: Color(red: 0.35, green: 0.52, blue: 1.0).opacity(0.45), radius: 5, y: 0)
            }
            .frame(width: 30, height: 30)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.selectorSpring) { isDotHovered = hovering }
        }
        .position(x: x, y: y)
        .accessibilityIdentifier("orbit-selection-dot")
        .accessibilityLabel("Ask about selection")
        .help("Ask about selection · Return to answer here, ⌘Return to run in background")
        .transition(
            .orbitFluidPop(
                anchor: .center,
                appearScale: 0.45,
                dismissScale: 0.50,
                appearBlur: 3,
                dismissBlur: 4
            ))
    }

    private func expandedCard(anchor: OrbitSelectionDotController.Anchor, in size: CGSize) -> some View {
        let cardWidth: CGFloat = 356
        let colRight = anchor.columnRightNormalized * size.width
        let proposedX = colRight + 20
        let x: CGFloat =
            (proposedX + cardWidth + 16 <= size.width)
            ? proposedX
            : max(16, size.width - cardWidth - 18)
        let y = max(20, min(size.height - 240, anchor.dotNormalizedY * size.height - 32))

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                OrbitPaletteTextField(
                    text: Binding(get: { controller.draft }, set: { controller.draft = $0 }),
                    placeholder: controller.answer.isEmpty ? "Ask anything, or ⏎ to check…" : "Refine in place…",
                    focusRevision: caretFocusRevision, selectAllOnFocus: false,
                    onReturn: { flags in
                        guard !checking else { return }
                        controller.submit(ask: ohm?.activate().ask, spaceID: spaceID)
                        if flags.contains(.command), controller.activeThreadID != nil { _ = controller.promote() }
                    }, onEscape: controller.dismiss
                )
                .frame(height: 20)

                if controller.activeThreadID == nil { checkAgainst(anchor) }
                if checking || controller.isStreaming {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.72)
                        .accessibilityIdentifier("orbit-selection-dot-streaming")
                }

                Button {
                    controller.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(secondaryInk)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(controller.activeThreadID == nil ? "Close" : "Discard conversation")
                .help(controller.activeThreadID == nil ? "Close" : "Stop and discard this conversation (Esc)")
            }

            if let source = controller.turn?.attachedPage?.sources?.first {
                Label(source.title, systemImage: "text.quote").font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            if !controller.answer.isEmpty {
                Rectangle().fill(hairline).frame(height: 0.5)
                OrbitAskMarkdownView(
                    text: Self.streamingSafeMarkdown(controller.answer, isStreaming: controller.isStreaming),
                    bodyFont: .system(size: 13.5, weight: .regular),
                    mathFontSize: 14,
                    useSerif: false
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            }

            if controller.activeThreadID != nil {
                HStack(spacing: 14) {
                    Button("Keep in background") { _ = controller.promote() }
                        .help("Keep this conversation in Ask and return to the page")
                    Spacer(minLength: 0)
                    Button("Sidebar") {
                        if let id = controller.promote() { onOpenInSplit(id) }
                    }
                    Button("Full tab") {
                        if let id = controller.promote() { onOpenInTab(id) }
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(secondaryInk)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(width: cardWidth)
        .background {
            // Solid high-contrast surface for legible dense prose (after Reflex's Meniscus rule).
            RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                .fill(colorScheme == .dark ? Color(white: 0.115) : Color(white: 0.985))
        }
        .overlay {
            RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                .strokeBorder(OrbitTokens.windowSpecularRim(for: colorScheme), lineWidth: 0.5)
        }
        .orbitElevatedShadow(colorScheme: colorScheme, prominence: .popover)
        .offset(x: x, y: y)
        .onAppear { caretFocusRevision &+= 1 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-selection-dot-card")
        .accessibilityValue(controller.isStreaming ? "streaming" : "ready")
        .transition(
            .orbitFluidPop(
                anchor: .topLeading,
                appearScale: 0.88,
                dismissScale: 0.84,
                appearBlur: 4,
                dismissBlur: 5
            ))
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
        private var monitors: [Any] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }

            if let downMon = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
                guard let self, let win = self.window, event.window === win else { return event }
                self.mouseDownPoint = event.locationInWindow
                return event
            } {
                monitors.append(downMon)
            }

            if let upMon = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
                guard let self, let win = self.window, event.window === win, !self.isPalettePresented else {
                    return event
                }
                let upPt = event.locationInWindow
                let inWebArea = upPt.y < (win.contentLayoutRect.maxY - 40)
                if inWebArea {
                    let dragged = self.mouseDownPoint.map { hypot($0.x - upPt.x, $0.y - upPt.y) > 4 } ?? false
                    let isMultiClick = event.clickCount >= 2
                    if dragged || isMultiClick || !self.isDotExpanded {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                            self?.onMouseUpInWebContent?()
                        }
                    }
                }
                self.mouseDownPoint = nil
                return event
            } {
                monitors.append(upMon)
            }

            if let keyMon = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                guard let self, let win = self.window, event.window === win, !self.isPalettePresented else {
                    return event
                }
                if event.keyCode == 53 && self.isDotExpanded {
                    if let tv = win.firstResponder as? NSTextView, tv.hasMarkedText() {
                        return event
                    }
                    self.onEscape?()
                    return nil
                }
                return event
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
