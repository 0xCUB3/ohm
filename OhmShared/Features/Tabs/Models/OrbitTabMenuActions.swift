import Foundation

/// What a tab's menu does alike in every window on the Mac, iPhone and iPad: whether it offers it for the tab, in which
/// words, and how it does it. An open menu can outlive what it was made for, so it keeps the tab, Space and profile it
/// was made with, and does nothing once the window no longer shows them unlocked.
@MainActor
struct OrbitTabMenuActions<Root: BrowserWindowRootModel> {
    // MARK: - Variables

    let assignment: BrowserSpaceRuntimeAssignment
    private let tab: TabStateModel
    private let tabID: UUID
    private let model: Root

    private var browser: BrowserStore { model.browser }

    /// Whether the window still shows the menu's Space, unlocked and in the same profile, and the Space still has the tab.
    var areCurrent: Bool {
        browser.selectedUnlockedSpace(matching: assignment, accessController: model.spaceAccess)?.shownTab(tabID) != nil
    }

    /// The open Spaces the tab can go to.
    var destinations: [SpaceModel] {
        guard !browser.isPrivateBrowsing else { return [] }
        return browser.availableTabMoveDestinationSpaces(from: assignment, accessController: model.spaceAccess).filter {
            browser.canMoveTab(tabID, matching: assignment, into: BrowserSpaceRuntimeAssignment(space: $0))
        }
    }

    // MARK: - Initializers

    init(tab: TabStateModel, space: SpaceModel, model: Root) {
        assignment = BrowserSpaceRuntimeAssignment(space: space)
        self.tab = tab
        tabID = tab.id
        self.model = model
    }

    // MARK: - Actions - Items

    /// Mutes the tab or lets it be heard, while there is something to hear.
    var mute: OrbitTabMenuItem? {
        let owner = BrowserTabRuntimeAssignment(
            tabID: tabID, spaceID: assignment.spaceID, profileID: assignment.profileID)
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
            if browser.duplicateTab(tabID, matching: assignment) != nil { follow() }
        }
    }

    var pin: OrbitTabMenuItem {
        let isPinned = tab.placement == .pinned
        return item(
            isPinned ? String(localized: "Unpin Tab") : String(localized: "Pin Tab"), isPinned ? "pin.slash" : "pin"
        ) {
            do {
                _ = try browser.togglePin(tabID)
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
                let target = BrowserSpaceRuntimeAssignment(space: destination)
                var choice = item(destination.settings.name, symbol.isEmpty ? "circle.grid.2x2" : symbol) {
                    move(to: target)
                }
                choice.spaceID = destination.id
                return choice
            })
    }

    /// An item that does `perform` only while the menu's tab is still there for it.
    func item(
        _ title: String, _ symbol: String, isDestructive: Bool = false, perform: @escaping @MainActor () -> Void
    ) -> OrbitTabMenuItem {
        OrbitTabMenuItem(title: title, symbol: symbol, isDestructive: isDestructive) { run(perform) }
    }

    // MARK: - Actions - Performing

    func run(_ action: @MainActor () -> Void) { if areCurrent { action() } }

    private func move(to destination: BrowserSpaceRuntimeAssignment) {
        guard browser.unlockedSpace(matching: destination, accessController: model.spaceAccess) != nil,
            browser.moveTab(tabID, matching: assignment, into: destination)
        else { return }
        browser.consumeMovedTabActivation()
        follow()
    }

    private func follow() {
        model.pages.reconcile()
        model.pages.select(at: .now)
    }
}
