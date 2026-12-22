import Foundation

/// Links in a chat, whether in its text or in a visual.
extension MobileBrowserRootModel {
    // MARK: - Actions

    /// Follows `url`, which the person pressed in a chat. A time in a video this
    /// Space already has open moves that video; any other link opens in a tab.
    func openAskLink(_ url: URL) {
        guard ExternalWebLink.accepts(url), !browser.isPrivateBrowsing, !selectedSpaceIsLocked,
            let space = browser.shownSpace
        else { return }
        if let moment = OrbitAskVideoMoment(url: url),
            let playing = space.tabs.models.first(where: { tab in
                tab.url.flatMap(URL.init(string:)).map(moment.isShown(at:)) == true
            })
        {
            browser.selectTab(playing.id)
            pages.select()
            let assignment = BrowserTabRuntimeAssignment(
                tabID: playing.id, spaceID: space.id, profileID: space.profileID)
            Task {
                // A page whose player hasn't started takes the time from its address instead.
                if await pages.residentPage(matching: assignment)?.seekVideo(to: moment) != true {
                    pages.selectAndNavigate(to: moment.url.absoluteString)
                }
            }
        } else {
            guard browser.openNewTab(url: url, matching: BrowserSpaceRuntimeAssignment(space: space)) != nil else {
                return
            }
            pages.selectAndNavigate(to: url.absoluteString)
        }
        send(.close)
        navigation.selectTab()
        followSelection()
    }
}
