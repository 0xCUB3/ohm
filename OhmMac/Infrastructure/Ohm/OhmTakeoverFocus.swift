import Foundation
import OhmDeviceLink

/// The focused text field on a streamed page: where it is and what kind of field it is, never what is in it.
struct TakeoverFocusedField: Equatable, Sendable {
    let point: TakeoverPoint
    let rect: TakeoverRect
    let kind: TakeoverFieldKind
    var hasUsername = false
    var hasPassword = false
}

/// Whether a text field on a streamed page has the focus, where it lies, and what kind of field it is, as last seen.
///
/// The page is asked in the background, so neither typing nor a frame ever waits for its answer.
@MainActor
final class OhmTakeoverFocus {
    // MARK: - Static Variables

    /// The page can move the focus by itself, so an answer is good only for a while.
    private static let lifetime: Duration = .milliseconds(750)
    /// The page may still be handling the input that moved the focus as it is asked.
    private static let settling: Duration = .milliseconds(150)

    // MARK: - Variables

    /// Called once a field took the focus, lost it, or changed kind.
    var onChange: (() -> Void)?

    private let document: () -> Int
    private let look: () async -> TakeoverFocusedField?
    private var field: TakeoverFocusedField?
    private var seenDocument: Int?
    private var expiry = ContinuousClock.now
    private var looking: Task<Void, Never>?
    /// Whether input may have moved the focus since the page was last asked.
    private var isMoved = false

    /// The focused field when it took the focus, or nil when none has it.
    var current: TakeoverFocusedField? {
        let isSameDocument = seenDocument == document()
        if !isSameDocument || .now >= expiry { lookAgain() }
        return isSameDocument ? field : nil
    }

    // MARK: - Initializers

    /// `document` counts the page's documents, and `look` asks the page itself.
    init(document: @escaping () -> Int, look: @escaping () async -> TakeoverFocusedField?) {
        self.document = document
        self.look = look
    }

    // MARK: - Actions

    /// Asks the page again after input that can move the focus.
    func inputMovedFocus() {
        isMoved = true
        lookAgain()
    }

    func stop() {
        looking?.cancel()
        looking = nil
        onChange = nil
    }

    private func lookAgain() {
        guard looking == nil else { return }
        looking = Task { [weak self] in
            while let self, !Task.isCancelled {
                let (moved, asked) = (isMoved, document())
                isMoved = false
                let found = await look()
                guard !Task.isCancelled else { return }
                take(found, in: asked, afterMove: moved)
                if !isMoved { break }
            }
            if !Task.isCancelled { self?.looking = nil }
        }
    }

    private func take(_ found: TakeoverFocusedField?, in asked: Int, afterMove moved: Bool) {
        let previous = seenDocument == asked ? field : nil
        // A field keeps the place it took the focus at while the page only scrolls under it.
        if previous == nil || found == nil || found?.kind != previous?.kind || moved { field = found }
        seenDocument = asked
        expiry = .now + (moved ? Self.settling : Self.lifetime)
        if (previous != nil) != (found != nil) || previous?.kind != found?.kind { onChange?() }
    }
}
