import WebKit

@testable import OhmMobile

extension MobileBrowserPageStore {
    /// Shows Space `spaceID` in the store's scene on the tab it last showed
    /// there, then presents what the scene shows.
    func present(space spaceID: UUID, at time: Date = .now) {
        browser.selectSpace(spaceID)
        select(at: time)
    }
}

extension SpaceState.Seed {
    static func mobile(_ index: Int, locked: Bool = false, tabs: [TabState.Seed]? = nil) -> Self {
        var space = Self(
            id: UUID(fixed: index * 10 + 2), profileID: UUID(fixed: index * 10 + 3),
            name: "Space \(index)", symbol: "circle", accent: .indigo, folders: [],
            tabs: tabs ?? [.startPage(id: UUID(fixed: index * 10 + 1), placement: .current)])
        if locked { space.settings.accessPolicy = .deviceOwnerAuthentication }
        return space
    }
}

extension MobileBrowserRootModel {
    /// A window on the first tab of its first Space, with a separate website data store per profile.
    static func fixture(
        _ first: SpaceState.Seed, others: [SpaceState.Seed] = [],
        core: OhmKernel = .hostingPages(contentRuleLists: EmptyMobileRootContentRuleListProvider())
    ) -> MobileBrowserRootModel {
        let spaces = [first] + others
        let tabs = Dictionary(
            uniqueKeysWithValues: spaces.compactMap { space in
                space.tabs.first.map { (space.id, $0.id) }
            })
        let browser = BrowserStore.hostingPages(.init(spaces: spaces), showing: first.id, tabs: tabs, core: core)
        return MobileBrowserRootModel(
            browser: browser, pages: MobileBrowserPageStore(browser: browser, usesEphemeralWebsiteDataStores: true),
            spaceAccess: BrowserSpaceAccessController(core: core, authenticator: MobileRootDeviceAuthenticator()),
            windowState: nil, startupBehavior: .lastActiveTab)
    }
}

@MainActor
private final class EmptyMobileRootContentRuleListProvider: BrowserContentRuleListProviding {
    func balancedRuleLists() async throws -> [WKContentRuleList] { [] }
}

@MainActor
private final class MobileRootDeviceAuthenticator: BrowserDeviceAuthenticating {
    func authenticate(reason: String) async throws -> Bool { true }
}
