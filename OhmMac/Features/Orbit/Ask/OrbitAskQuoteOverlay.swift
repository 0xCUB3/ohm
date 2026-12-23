import OhmCore
import SwiftUI

/// What words selected in a chat offer, beside them, and the comment on the quote they became.
struct OrbitAskQuoteOverlay: View {
    // MARK: - Variables

    let quoting: OrbitAskQuoting
    let ask: AskSessionStore
    let thread: BrowserAskThread
    /// Asks about a quote in a new chat that starts as this one did up to there, where that can be.
    let branch: ((ChatQuote) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isAimed: Bool

    // MARK: - Body

    var body: some View {
        let picked = quoting.picked
        ZStack(alignment: .topLeading) {
            OrbitSelectionActionsLayout(page: picked?.window ?? .zero) {
                if let picked {
                    OrbitSelectionActionsBar {
                        OrbitSelectionAction(
                            title: picked.quote == nil ? "Shorten Selection" : "Quote", symbol: "text.quote"
                        ) { quoting.quote(picked) }
                        .disabled(picked.quote == nil)
                        .focusable()
                        .focused($isAimed)
                        .onKeyPress(keys: [.return, .space]) { _ in
                            quoting.quote(picked)
                            return .handled
                        }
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
                    .transition(reduceMotion ? .opacity : .orbitFluidPop(anchor: picked.isBackward ? .bottom : .top))
                    .layoutValue(key: OrbitSelectionActionsLayout.SelectionKey.self, value: picked.selection)
                    .accessibilityIdentifier("orbit-ask-selection-actions")
                }
            }
            if let comment = quoting.comment, let place = comment.place {
                Color.clear
                    .frame(width: 1, height: place.height)
                    .ohmPopover(
                        isPresented: Binding(get: { quoting.comment != nil }, set: { _ in }),
                        arrowEdge: comment.isBackward ? .top : .bottom
                    ) {
                        OrbitAskQuoteCommentView(
                            quoting: quoting, quote: ask.quotes(for: thread.id).first { $0.id == comment.quoteID })
                    }
                    .offset(x: place.minX, y: place.minY)
                    .id(comment.quoteID)
            }
        }
        .animation(picked != nil ? OrbitTokens.floatAppearSpring : OrbitTokens.floatDismissSpring, value: picked != nil)
        .orbitEscapeMonitor(isActive: picked != nil) { quoting.clear() }
        .onChange(of: quoting.isAimed) { _, isOn in isAimed = isOn }
    }

    // MARK: - Actions

    private func read(from quote: ChatQuote) {
        guard let turn = thread.turns.first(where: { $0.id == quote.turnID }) else { return }
        OrbitAskSpeaker.shared.read(turn.id, turn.reply, from: quote)
        quoting.clear()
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
