import Foundation

/// The one live viewing this Mac serves at a time, whichever host opened it. A new one ends the one before, and what an
/// ended one still does reaches nothing.
@MainActor
final class OhmLiveSessions {
    // MARK: - Variables

    private var current: (id: UUID, end: @MainActor () -> Void)?

    // MARK: - Actions

    /// Makes `id` the one there is. `end` is called if another takes its place, and not when it ends by itself.
    func begin(_ id: UUID, end: @escaping @MainActor () -> Void) {
        let replaced = current
        current = (id, end)
        if let replaced, replaced.id != id { replaced.end() }
    }

    func finish(_ id: UUID) { if current?.id == id { current = nil } }
}
