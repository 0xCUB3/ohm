import Observation
import SwiftUI

/// Follows one page's selection while its actions show.
@Observable
@MainActor
final class OrbitSelectionActionsModel {
    // MARK: - Static Variables

    /// How long the page takes to apply the event that made the selection.
    private static let pointerDelay = Duration.milliseconds(40)

    // MARK: - Variables

    private(set) var selection: OrbitPageSelection?
    /// Whether the page is still scrolling or the selection still changing,
    /// which hides the actions until their place is known again.
    private(set) var isMoving = false
    /// Whether the translation is open. It keeps the actions, which it points
    /// at, and takes them with it when it closes.
    var isTranslating = false {
        didSet { if oldValue, !isTranslating { dismiss() } }
    }
    @ObservationIgnored private var following: Task<Void, Never>?

    var isShown: Bool { selection != nil && !isMoving }

    // MARK: - Actions - Following

    /// Looks for a selection the pointer or the keyboard just made, and
    /// follows it until it clears or scrolls out of view.
    func follow(_ page: BrowserPage, settling: Bool) {
        guard !isTranslating else { return }
        following?.cancel()
        following = Task { [weak self] in
            if !settling { try? await Task.sleep(for: Self.pointerDelay) }
            var settling = settling
            while !Task.isCancelled {
                do {
                    let next = try await OrbitPageSelection.read(in: page, settling: settling)
                    guard let self, !Task.isCancelled else { return }
                    guard let next, next.isEndVisible else {
                        if !self.isTranslating { self.dismiss() }
                        return
                    }
                    if self.selection != next { self.selection = next }
                    self.isMoving = false
                    settling = try await OrbitPageSelection.waitForChange(in: page)
                    guard !Task.isCancelled else { return }
                    if settling, !self.isTranslating { self.isMoving = true }
                } catch {
                    // A page that stopped answering never showed a selection,
                    // or is going away with the one it had.
                    if !Task.isCancelled { self?.dismiss() }
                    return
                }
            }
        }
    }

    func dismiss() {
        following?.cancel()
        following = nil
        selection = nil
        isMoving = false
        if isTranslating { isTranslating = false }
    }
}
