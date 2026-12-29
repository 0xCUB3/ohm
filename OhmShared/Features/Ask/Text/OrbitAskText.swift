import OhmCore
import SwiftUI

/// The one view all of Ask's text is in: a reply's prose, code, what a command printed, a diff. It is selected as one
/// text, and only the part a change touched is set again, so a reply streams and a long output scrolls without a hitch.
struct OrbitAskText {
    // MARK: - Types

    enum Shape: Equatable {
        /// As tall as its text, which wraps.
        case flow
        /// The same, and no wider than its text.
        case hug
        /// Scrolls past `tallest`, and sideways unless its lines wrap.
        case box(wraps: Bool, tallest: CGFloat)

        var isBox: Bool { if case .box = self { true } else { false } }
        var wraps: Bool { if case .box(false, _) = self { false } else { true } }
        var tallest: CGFloat { if case .box(_, let tallest) = self { tallest } else { .infinity } }
    }

    /// Which ends of the text a box cuts off.
    struct Cut: Equatable {
        var above = false
        var below = false
    }

    // MARK: - Static Variables

    /// How narrow a text that hugs its words gets, in a column that has no room.
    private static let narrowest: CGFloat = 36

    // MARK: - Variables

    /// The text in parts that rarely change once written, such as a paragraph each.
    let parts: [NSAttributedString]
    var shape = Shape.flow
    /// How tall the person made a box, which is never taller than its text.
    var height: CGFloat?
    /// Whether a box opens at its end and stays there while text is added, until the person scrolls up.
    var followsEnd = false
    /// Whether the view clips to a finite proposed height (used by `OrbitAskFoldLayout`).
    var clipsToHeight = false
    /// The words to mark, and which of their places is the current one.
    var found = OrbitAskFound()
    /// The icons of the sites it links to.
    var icons: [String: FaviconAssets.Image?] = [:]
    var cut: Binding<Cut>?

    // MARK: - Actions

    @MainActor
    func size(of view: OrbitAskTextView, in proposal: ProposedViewSize) -> CGSize? {
        view.tallest = height ?? shape.tallest
        let measured: CGSize
        if shape == .hug {
            measured = view.size(in: max(proposal.width ?? .infinity, Self.narrowest))
        } else {
            guard let width = proposal.width, width > 0, width.isFinite else { return nil }
            measured = view.size(in: width)
        }
        if clipsToHeight, let limit = proposal.height, limit.isFinite {
            return CGSize(width: measured.width, height: min(measured.height, max(0, limit)))
        }
        return measured
    }

    @MainActor
    func update(_ view: OrbitAskTextView, in environment: EnvironmentValues) {
        view.openURL = { environment.openURL($0) }
        view.fileLinkActions = environment.orbitAskFileLinkActions
        view.source = environment.orbitAskSource
        view.quoting = environment.orbitAskQuoting
        view.actions = environment.orbitAskTextActions
        view.onCut = { [cut] in if cut?.wrappedValue != $0 { cut?.wrappedValue = $0 } }
        view.followsEnd = followsEnd
        view.pace = environment.accessibilityReduceMotion ? nil : environment.orbitAskPace
        view.links = environment.orbitAskLinks
        view.layout.icons = icons
        view.layout.isDark = environment.colorScheme == .dark
        view.show(parts)
        view.mark(found)
    }
}

/// The words Find in Chat looks for in one text, and which of their places there it is at.
struct OrbitAskFound: Equatable {
    var words = ""
    var current: Int?
}

/// Something a text's menu offers besides what it does with every text.
struct OrbitAskTextAction {
    let title: String
    let symbol: String
    let perform: @MainActor () -> Void
}

/// Actions invoked when clicking, Option-clicking, or right-clicking an inline file reference in Ask prose.
@MainActor
struct OrbitAskFileLinkActions {
    let workspacePath: String?
    let isRemote: Bool
    /// Opens the file; `prefersQuickLook` is true for Option-click.
    let open: (ChatFileLink, URL, Bool) -> Void
    let openInTab: ((ChatFileLink, URL) -> Void)?
    let quickLook: (ChatFileLink, URL) -> Void
}

extension EnvironmentValues {
    @Entry var orbitAskTextActions: [OrbitAskTextAction] = []
    @Entry var orbitAskFileLinkActions: OrbitAskFileLinkActions?
}
