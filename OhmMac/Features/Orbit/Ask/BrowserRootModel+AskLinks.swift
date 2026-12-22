import Foundation

/// Links in a chat, whether in its text or in a visual.
extension BrowserRootModel {
    // MARK: - Actions

    /// Follows `url`, which the person pressed in a chat. A time in a video this
    /// Space already has open moves that video. Any other link opens as one
    /// from another app would, in Ohm whatever the default browser is.
    func openAskLink(_ url: URL) {
        guard ExternalWebLink.accepts(url) else { return }
        if let moment = OrbitAskVideoMoment(url: url), show(moment) { return }
        OrbitSettingsPlatform.openInOhm(url)
    }

    /// Opens `file`, a visual saved as a page, in a tab of the shown Space.
    func openAskVisual(_ file: URL) {
        guard ExternalLocalDocument.accepts(file), !selectedSpaceIsLocked, let space = browser.shownSpace,
            browser.openNewTab(url: file, matching: BrowserSpaceRuntimeAssignment(space: space)) != nil
        else { return }
        pages.select()
        pages.load(file)
    }

    /// Moves the video a tab of the shown Space plays, answering whether one has it.
    private func show(_ moment: OrbitAskVideoMoment) -> Bool {
        guard let space = browser.shownSpace else { return false }
        let shown = browser.shownTab?.id
        let tabs = space.tabs.models
        // The tab on screen first, then the first other one with the video.
        let playing = (tabs.filter { $0.id == shown } + tabs.filter { $0.id != shown }).first { tab in
            askPage(tab.id)?.live.documentURL.map(moment.isShown(at:)) == true
        }
        guard let playing else { return false }
        if playing.id != shown {
            browser.selectTab(playing.id)
            pages.select()
        }
        Task {
            let answer = await askPage(playing.id)?.enginePage.evaluate(
                moment.seekScript, in: .agent, timeout: .seconds(2))
            // A page whose player hasn't started takes the time from its address instead.
            if answer?.json != "true", browser.shownTab?.id == playing.id { pages.load(moment.url) }
        }
        return true
    }
}
