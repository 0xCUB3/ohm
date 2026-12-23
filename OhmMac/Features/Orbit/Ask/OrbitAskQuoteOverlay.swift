import OhmCore
import SwiftUI

/// What words selected in a chat offer, beside them, and the comment on the quote they became.
struct OrbitAskQuoteOverlay: View {
    // MARK: - Static Variables

    private static let space = "orbit-ask-quotes"

    // MARK: - Variables

    let quoting: OrbitAskQuoting
    let thread: BrowserAskThread
    /// Asks about a quote in a new chat that starts as this one did up to there, where that can be.
    let branch: ((ChatQuote) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var offer = CGRect.null

    // MARK: - Body

    var body: some View {
        let picked = quoting.picked
        ZStack(alignment: .topLeading) {
            if picked != nil { OrbitAskPressMonitor(offer: offer, onPressElsewhere: quoting.clear) }
            OrbitSelectionActionsLayout(page: picked?.window ?? .zero) {
                if let picked {
                    OrbitSelectionActionsBar {
                        OrbitSelectionAction(
                            title: picked.quote == nil ? "Shorten Selection" : "Quote", symbol: "text.quote",
                            isAimed: quoting.isAimed
                        ) { quoting.quote(picked) }
                        .disabled(picked.quote == nil)
                        if let branch, let quote = picked.quote,
                            thread.turns.contains(where: { $0.id == quote.turnID && !$0.state.isRunning })
                        {
                            OrbitSelectionAction(title: "New Chat", symbol: "arrow.triangle.branch") {
                                quoting.clear()
                                branch(quote)
                            }
                        }
                        if let quote = picked.quote, quote.place == .reply {
                            OrbitSelectionAction(title: "Read from Here", symbol: "speaker.wave.2") {
                                read(from: quote)
                            }
                        }
                    }
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named(Self.space))
                    } action: {
                        offer = $0
                    }
                    .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: picked.isBackward ? .bottom : .top))
                    .layoutValue(key: OrbitSelectionActionsLayout.SelectionKey.self, value: picked.selection)
                    .accessibilityIdentifier("orbit-ask-selection-actions")
                }
            }
            // Always there, since a popover opens only from what was there before.
            let place = quoting.comment?.place ?? .zero
            Color.clear
                .frame(width: 1, height: max(1, place.height))
                .ohmPopover(
                    isPresented: quoting.isCommenting(),
                    arrowEdge: quoting.comment?.isBackward == true ? .top : .bottom
                ) { OrbitAskQuoteCommentView(quoting: quoting) }
                .offset(x: place.minX, y: place.minY)
                .allowsHitTesting(false)
        }
        .coordinateSpace(.named(Self.space))
        .animation(picked != nil ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring, value: picked != nil)
        .onChange(of: activeState) { quoting.come(toFront: activeState == .key) }
        .orbitEscapeMonitor(isActive: picked != nil) { quoting.clear() }
    }

    // MARK: - Actions

    private func read(from quote: ChatQuote) {
        guard let turn = thread.turns.first(where: { $0.id == quote.turnID }) else { return }
        OrbitAskSpeaker.shared.read(turn.id, turn.reply, from: quote)
        quoting.clear()
    }
}

/// Hears a press anywhere but on what the selection offers, which takes the selection back.
private struct OrbitAskPressMonitor: NSViewRepresentable {
    // MARK: - Variables

    let offer: CGRect
    let onPressElsewhere: () -> Void

    // MARK: - Actions

    func makeNSView(context: Context) -> MonitorView { MonitorView(self) }
    func updateNSView(_ view: MonitorView, context: Context) { view.monitor = self }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: OrbitEventMonitorView {
        var monitor: OrbitAskPressMonitor

        override var isFlipped: Bool { true }
        override var events: NSEvent.EventTypeMask { .leftMouseDown }

        init(_ monitor: OrbitAskPressMonitor) {
            self.monitor = monitor
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func handle(_ event: NSEvent) -> Bool {
            // Shift goes on with the selection.
            if event.window === window, !event.modifierFlags.contains(.shift),
                !monitor.offer.contains(convert(event.locationInWindow, from: nil))
            {
                monitor.onPressElsewhere()
            }
            return false
        }
    }
}

extension OrbitAskQuoting.Picked {
    /// The same as a page says it, whose actions are placed alike.
    fileprivate var selection: OrbitPageSelection {
        func shown(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -window.minX, dy: -window.minY) }
        return OrbitPageSelection(
            text: "", lines: lines.map(shown), end: shown(end), viewport: window.size, isBackward: isBackward,
            isRightToLeft: false, isEndVisible: true)
    }
}
