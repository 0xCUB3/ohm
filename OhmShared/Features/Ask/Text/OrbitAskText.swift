import SwiftUI

/// The one view all of Ask's text is in: a reply's prose, code, what a command printed, a diff. It is selected as one
/// text, and only the part a change touched is set again, so a reply streams and a long output scrolls without a hitch.
struct OrbitAskText {
    // MARK: - Types

    enum Shape: Equatable {
        /// As tall as its text, which wraps.
        case flow
        /// Scrolls past `tallest`, and sideways unless its lines wrap.
        case box(wraps: Bool, tallest: CGFloat)

        var wraps: Bool { if case .box(false, _) = self { false } else { true } }
        var tallest: CGFloat { if case .box(_, let tallest) = self { tallest } else { .infinity } }
    }

    /// Which ends of the text a box cuts off.
    struct Cut: Equatable {
        var above = false
        var below = false
    }

    // MARK: - Variables

    /// The text in parts that rarely change once written, such as a paragraph each.
    let parts: [NSAttributedString]
    var shape = Shape.flow
    /// How tall the person made a box, which is never taller than its text.
    var height: CGFloat?
    /// Whether a box opens at its end and stays there while text is added, until the person scrolls up.
    var followsEnd = false
    /// The words to mark, and which of their places is the current one.
    var found = OrbitAskFound()
    var cut: Binding<Cut>?

    // MARK: - Actions

    @MainActor
    private func size(of view: OrbitAskTextView, in proposal: ProposedViewSize) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        view.tallest = height ?? shape.tallest
        return CGSize(width: width, height: view.height(in: width))
    }

    @MainActor
    private func update(_ view: OrbitAskTextView, in environment: EnvironmentValues) {
        view.openURL = { environment.openURL($0) }
        view.quote = environment.orbitAskQuote.take
        view.onCut = { [cut] in if cut?.wrappedValue != $0 { cut?.wrappedValue = $0 } }
        view.followsEnd = followsEnd
        view.show(parts)
        view.mark(found)
    }
}

#if os(macOS)
    extension OrbitAskText: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            let text = OrbitAskTextView(shape: shape)
            return shape == .flow ? text : OrbitAskTextScroller(text)
        }

        func updateNSView(_ view: NSView, context: Context) {
            Self.text(in: view).map { update($0, in: context.environment) }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
            Self.text(in: nsView).flatMap { size(of: $0, in: proposal) }
        }

        @MainActor
        private static func text(in view: NSView) -> OrbitAskTextView? {
            view as? OrbitAskTextView ?? (view as? NSScrollView)?.documentView as? OrbitAskTextView
        }
    }
#else
    extension OrbitAskText: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView {
            let text = OrbitAskTextView(shape: shape)
            return shape.wraps ? text : OrbitAskTextScroller(text)
        }

        func updateUIView(_ view: UIView, context: Context) {
            Self.text(in: view).map { update($0, in: context.environment) }
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
            Self.text(in: uiView).flatMap { size(of: $0, in: proposal) }
        }

        private static func text(in view: UIView) -> OrbitAskTextView? {
            view as? OrbitAskTextView ?? (view as? OrbitAskTextScroller)?.text
        }
    }
#endif

/// The words Find in Chat looks for in one text, and which of their places there it is at.
struct OrbitAskFound: Equatable {
    var words = ""
    var current: Int?
}

/// Takes words the person selected into the message field.
struct OrbitAskQuote {
    var take: ((String) -> Void)?
}

extension EnvironmentValues {
    @Entry var orbitAskQuote = OrbitAskQuote()
}
