import Foundation

/// Which Spaces of a window's workspace are unlocked and available.
extension BrowserStore {
    var availableSpaces: [SpaceModel] {
        spaceModels.filter { !isDeleting($0.id) }
    }

    func unlockedSpace(
        matching assignment: BrowserSpaceRuntimeAssignment,
        accessController: BrowserSpaceAccessController
    ) -> SpaceModel? {
        guard !isDeleting(assignment.spaceID), let space = spaceModel(assignment.spaceID),
            space.profileID == assignment.profileID, !accessController.isLocked(space)
        else { return nil }
        return space
    }

    func selectedUnlockedSpace(
        matching assignment: BrowserSpaceRuntimeAssignment,
        accessController: BrowserSpaceAccessController
    ) -> SpaceModel? {
        guard selectedSpaceID == assignment.spaceID else { return nil }
        return unlockedSpace(matching: assignment, accessController: accessController)
    }

    func showsSelectedSpaceActions(accessController: BrowserSpaceAccessController) -> Bool {
        guard let space = shownSpace else { return false }
        return !accessController.isLocked(space)
    }

    func availableTabMoveDestinationSpaces(
        from sourceAssignment: BrowserSpaceRuntimeAssignment,
        accessController: BrowserSpaceAccessController
    ) -> [SpaceModel] {
        guard selectedUnlockedSpace(matching: sourceAssignment, accessController: accessController) != nil
        else { return [] }
        return availableSpaces.filter { space in
            space.id != sourceAssignment.spaceID && !accessController.isLocked(space)
        }
    }
}

struct BrowserSpaceIdentity: Equatable, Identifiable {
    let id: UUID
    let profileID: UUID
    private(set) var name: String
    private(set) var symbol: String
    let accent: SpaceAccent
    private(set) var branding: SpaceBranding
    let requiresAuthentication: Bool

    var assignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(spaceID: id, profileID: profileID)
    }

    @MainActor
    init(space: SpaceModel) {
        id = space.id
        profileID = space.profileID
        name = space.settings.name
        symbol = space.settings.symbol
        accent = space.settings.accent
        branding = space.settings.look
        requiresAuthentication = space.settings.requiresAuthentication
    }

    init(dockSpace space: DockMenuSpace) {
        id = space.spaceID
        profileID = space.profileID
        name = space.name
        symbol = space.symbol
        accent = space.accent
        branding = space.look
        requiresAuthentication = space.isLocked
    }
}

@MainActor
protocol BrowserSpaceIdentifying: Identifiable where ID == UUID {
    var identity: BrowserSpaceIdentity { get }
}

extension BrowserSpaceIdentity: BrowserSpaceIdentifying {
    var identity: BrowserSpaceIdentity { self }
}

extension SpaceModel: BrowserSpaceIdentifying {
    var identity: BrowserSpaceIdentity { BrowserSpaceIdentity(space: self) }
}
