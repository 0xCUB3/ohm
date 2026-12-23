import Foundation

/// The groups of this window's workspace, read from the core's read model. A
/// group is a primary and the Sub-Spaces that joined its session, in order:
/// they browse with one profile, the primary keeps the group's history and
/// passwords, and its pinned tabs show in every Sub-Space unless the group
/// keeps them apart. A Space on its own is a group of one.
extension BrowserStore {
    // MARK: - Actions - Reading

    /// The primary of the group `space` belongs to: the Space whose session it
    /// joined, or the Space itself.
    func primary(of space: SpaceModel) -> SpaceModel {
        space.membership?.primaryID.flatMap(spaceModel) ?? space
    }

    /// `spaces`, in their order, split where one group ends and the next
    /// begins, as menus that list Spaces separate them.
    func grouped(_ spaces: [SpaceModel]) -> [[SpaceModel]] {
        var groups: [[SpaceModel]] = []
        for space in spaces {
            if let last = groups.last?.last, primary(of: last) === primary(of: space) {
                groups[groups.count - 1].append(space)
            } else {
                groups.append([space])
            }
        }
        return groups
    }

    /// The Spaces whose passwords the group of `spaceID` reads, the one that
    /// keeps its new passwords first: the group's primary, then the Sub-Spaces,
    /// which keep what they saved before they joined, as the core answers.
    func credentialSpaceIDs(of spaceID: UUID) -> [UUID] {
        (try? credentialAccess(.read, in: spaceID).vaults) ?? [spaceID]
    }
}
