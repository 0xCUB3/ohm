import Foundation

/// What a tab's menu does alike in every window on the Mac, iPhone and iPad: whether it offers it for the tab, in which
/// words, and how it does it. An item does nothing once a Space it reaches locks, as the menu may still be open.
@MainActor
struct OrbitTabMenuActions<Root: BrowserWindowRootModel> {
    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: Root

    private var browser: BrowserStore { model.browser }
    private var assignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }

    /// The open Spaces the tab can go to.
    var destinations: [SpaceModel] {
        guard !browser.isPrivateBrowsing else { return [] }
        return browser.availableTabMoveDestinationSpaces(from: assignment, accessController: model.spaceAccess).filter {
            browser.canMoveTab(tab.id, matching: assignment, into: BrowserSpaceRuntimeAssignment(space: $0))
        }
    }

    /// Mutes the tab or lets it be heard, while there is something to hear.
    var mute: OrbitTabMenuItem? {
        let owner = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        guard let audio = model.pages.mediaSession(matching: owner), audio.isAudible || audio.isMuted else {
            return nil
        }
        let isMuted = audio.isMuted
        return item(
            isMuted ? String(localized: "Unmute Tab") : String(localized: "Mute Tab"),
            isMuted ? "speaker.wave.2" : "speaker.slash"
        ) { model.pages.setMuted(!isMuted, matching: owner) }
    }

    var duplicate: OrbitTabMenuItem {
        item(String(localized: "Duplicate Tab"), "plus.square.on.square") {
            if browser.duplicateTab(tab.id, matching: assignment) != nil { follow() }
        }
    }

    var pin: OrbitTabMenuItem {
        let isPinned = tab.placement == .pinned
        return item(
            isPinned ? String(localized: "Unpin Tab") : String(localized: "Pin Tab"), isPinned ? "pin.slash" : "pin"
        ) {
            do {
                _ = try browser.togglePin(tab.id)
                model.pages.select(at: .now)
            } catch {
                BrowserNoticeCenter.shared.post(.failure(error.localizedDescription))
            }
        }
    }

    var moveToSpace: OrbitTabMenuItem? {
        let destinations = destinations
        guard !destinations.isEmpty else { return nil }
        return OrbitTabMenuItem(
            title: String(localized: "Move to Space"), symbol: "arrow.right.square",
            children: destinations.map { destination in
                let symbol = destination.settings.symbol
                var move = item(destination.settings.name, symbol.isEmpty ? "circle.grid.2x2" : symbol) {
                    self.move(to: destination)
                }
                move.spaceID = destination.id
                return move
            })
    }

    // MARK: - Actions

    private func item(
        _ title: String, _ symbol: String, perform: @escaping @MainActor () -> Void
    ) -> OrbitTabMenuItem {
        OrbitTabMenuItem(title: title, symbol: symbol) { if !model.spaceAccess.isLocked(space) { perform() } }
    }

    private func move(to destination: SpaceModel) {
        guard !model.spaceAccess.isLocked(destination),
            browser.moveTab(
                tab.id, matching: assignment, into: BrowserSpaceRuntimeAssignment(space: destination))
        else { return }
        browser.consumeMovedTabActivation()
        follow()
    }

    private func follow() {
        model.pages.reconcile()
        model.pages.select(at: .now)
    }
}
