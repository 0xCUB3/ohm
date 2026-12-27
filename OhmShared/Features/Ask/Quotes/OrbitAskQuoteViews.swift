import OhmCore
import SwiftUI

/// What a sent message quotes: the words with a little of what is around them. It leads back to them.
struct OrbitAskQuoteCard: View {
    // MARK: - Variables

    let quote: ChatQuote
    let go: () -> Void

    @Environment(\.ohmAccent) private var ohmAccent
    @State private var isHovered = false

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 8, style: .continuous) }
    private var words: AttributedString {
        func around(_ text: String) -> AttributedString {
            var text = AttributedString(text)
            text.foregroundColor = .secondary
            return text
        }
        var words = AttributedString(quote.text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        words.backgroundColor = ohmAccent.opacity(0.22)
        return (quote.before.isEmpty ? "" : around("…" + quote.before)) + words
            + (quote.after.isEmpty ? "" : around(quote.after + "…"))
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: go) {
                Text(words)
                    .font(.orbitAsk(12.5, iOS: .footnote))
                    .lineSpacing(2)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isHovered ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.tertiary), in: shape)
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help("Go to Quote")
            .accessibilityLabel(Text("Go to quote: \(quote.text)"))
            if let comment = quote.comment {
                Text(verbatim: comment).font(.orbitAsk(14, iOS: .body)).textSelection(.enabled)
            }
        }
    }
}

/// What the person says about a quote. Return keeps it, ⌘Return sends the message with it.
struct OrbitAskQuoteCommentView: View {
    // MARK: - Variables

    @Bindable var quoting: OrbitAskQuoting

    @State private var asksToDiscard = false
    @FocusState private var isFocused: Bool

    private var words: String { quoting.comment?.words ?? "" }
    private var isChanged: Bool {
        words.trimmingCharacters(in: .whitespacesAndNewlines) != quoting.comment?.kept ?? ""
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(
                "Add a comment…", text: Binding(get: { words }, set: { quoting.comment?.words = $0 }), axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(.orbitAsk(14, iOS: .body))
            .lineLimit(2...8)
            .focused($isFocused)
            .onKeyPress(.return, phases: .down) { press in
                // Another modifier breaks the line instead.
                guard press.modifiers.isEmpty || press.modifiers == .command else { return .ignored }
                quoting.save(sends: press.modifiers == .command)
                return .handled
            }
            .onKeyPress(.escape) {
                leave()
                return .handled
            }
            HStack(spacing: 8) {
                if asksToDiscard {
                    Text("Discard your comment?").font(.orbitAsk(12, iOS: .footnote)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Discard", role: .destructive, action: quoting.cancel)
                    Button("Keep Editing") { (asksToDiscard, isFocused) = (false, true) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Spacer(minLength: 0)
                    Button("Cancel", action: leave)
                    Button("Send") { quoting.save(sends: true) }.help("Save and Send (⌘Return)")
                    Button("Save") { quoting.save() }
                        .buttonStyle(.borderedProminent)
                        .help("Save to Message (Return)")
                }
            }
            #if os(macOS)
                .controlSize(.small)
            #endif
        }
        .padding(12)
        #if os(macOS)
            .frame(width: 320)
        #else
            .frame(minWidth: 300, maxWidth: 420)
        #endif
        .task { isFocused = true }
        .onChange(of: words) { asksToDiscard = false }
        .accessibilityIdentifier("orbit-ask-quote-comment")
    }

    // MARK: - Actions

    private func leave() { if isChanged, !asksToDiscard { asksToDiscard = true } else { quoting.cancel() } }
}

/// Says where in the window a chat's content is, for what `OrbitAskQuoting` places over it.
struct OrbitAskSpace {
    let quoting: OrbitAskQuoting

    @MainActor
    func make() -> OrbitAskSpaceView {
        let view = OrbitAskSpaceView()
        quoting.space = view
        return view
    }
}

/// Lies behind a chat's content.
final class OrbitAskSpaceView: OrbitPlatformView {
    #if os(macOS)
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #else
        var visibleRect: CGRect { bounds }
    #endif

    func place(of rect: CGRect, in view: OrbitPlatformView) -> CGRect { convert(rect, from: view) }
}
