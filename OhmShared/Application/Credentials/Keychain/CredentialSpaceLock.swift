import Foundation

/// What stands between the person and a secret saved in a Space. The library is
/// everyone's, but a lock goes on covering what was saved behind it: while the
/// Space is locked none of it shows or fills, in any Space, and once the Space
/// opens, has no lock any more or is gone, all of it does.
enum CredentialSpaceLock: Sendable {
    case gone
    case locked
    case unlocked
    /// The Space has no lock.
    case open

    // MARK: - Actions - Copies

    /// The Space, of two that saved one secret, whose lock covers it: the one
    /// that already let the person at it more freely. A Space that is gone let
    /// nobody at it.
    static func home(of kept: UUID, or other: UUID, locks: [UUID: CredentialSpaceLock]) -> UUID {
        func ease(_ spaceID: UUID) -> Int {
            switch locks[spaceID] ?? .gone {
            case .gone: 0
            case .locked, .unlocked: 1
            case .open: 2
            }
        }
        return ease(other) > ease(kept) ? other : kept
    }
}

/// Tells the lock of each Space secrets were saved in.
typealias CredentialSpaceLocks = @Sendable (Set<UUID>) async -> [UUID: CredentialSpaceLock]
