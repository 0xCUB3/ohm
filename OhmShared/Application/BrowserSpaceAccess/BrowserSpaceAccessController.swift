import Foundation

/// Whether a Space shows what it holds.
enum SpaceLock {
    /// Opens freely.
    case open
    /// Asks the device's owner first, and nobody has answered yet.
    case locked
    /// The system is asking the owner now.
    case asking
    /// The owner opened it for this process.
    case unlocked
}

/// The app's one answer to which Spaces show. The core keeps the grants and
/// the one request that can wait; this asks the device's owner and answers the
/// core.
@MainActor
final class BrowserSpaceAccessController {
    // MARK: - Variables

    private let core: OhmKernel
    private let authenticator: any BrowserDeviceAuthenticating
    /// Hears of a Space its owner just opened.
    var onUnlocked: ((UUID) -> Void)?

    /// Every locked Space, across the core's workspaces.
    var lockedSpaceIDs: Set<UUID> {
        Set(core.state.workspaces.values.flatMap { $0.spaces.models.filter(isLocked).map(\.id) })
    }

    // MARK: - Initializers

    init(core: OhmKernel, authenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()) {
        self.core = core
        self.authenticator = authenticator
    }

    // MARK: - Actions - Access

    func lock(of space: some BrowserSpaceIdentifying) -> SpaceLock {
        guard space.requiresAuthentication else { return .open }
        guard let access = core.state.spaceAccess[space.id] else { return .locked }
        return access.isUnlocked ? .unlocked : access.isAuthenticating ? .asking : .locked
    }

    func isLocked(_ space: some BrowserSpaceIdentifying) -> Bool {
        switch lock(of: space) {
        case .locked, .asking: true
        case .open, .unlocked: false
        }
    }

    /// Asks the owner to unlock a Space, and answers whether it shows. A lock
    /// while the system asks ends the request, so a late yes opens nothing.
    @discardableResult
    func unlock(_ space: some BrowserSpaceIdentifying) async -> Bool {
        (try? await requestUnlock(of: space)) ?? false
    }

    /// Unlocks as `unlock` does, and throws what kept the system from telling
    /// the owner, an owner who canceled included.
    func requestUnlock(of space: some BrowserSpaceIdentifying) async throws -> Bool {
        let request = UUID()
        guard lock(of: space) == .locked,
            let workspace = core.state.workspaces.values.first(where: { $0.spaces.model(space.id) != nil }),
            (try? core.send(
                BeginUnlockingSpace(workspaceID: workspace.id, spaceID: space.id, requestID: request))) != nil
        else { return !isLocked(space) }
        var isOwner = false
        var failure: (any Error)?
        do {
            isOwner = try await authenticator.authenticate(
                reason: String(localized: "Authenticate to unlock the \(space.identity.name) Space in Ohm."))
        } catch {
            failure = error
        }
        _ = try? core.send(FinishUnlockingSpace(spaceID: space.id, requestID: request, authenticated: isOwner))
        if let failure { throw failure }
        guard !isLocked(space) else { return false }
        onUnlocked?(space.id)
        return true
    }

    /// Whether a Space that asks for its owner is open now, so there is something to lock again.
    func canLock(_ space: some BrowserSpaceIdentifying) -> Bool {
        switch lock(of: space) {
        case .unlocked: true
        case .open, .locked, .asking: false
        }
    }

    func lock(_ spaceID: UUID) {
        _ = try? core.send(LockSpace(spaceID: spaceID))
    }

    /// Locks every Space. A scene the system's own prompt made inactive locks
    /// nothing while that prompt is up.
    func lockAll(sceneWentInactive: Bool = false) {
        _ = try? core.send(LockAllSpaces(sceneWentInactive: sceneWentInactive))
    }
}
