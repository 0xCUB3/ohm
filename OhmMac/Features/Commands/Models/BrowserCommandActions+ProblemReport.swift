import CoreGraphics

extension BrowserCommandActions {
    // MARK: - Actions - Problem Report

    /// Freezes what the window shows, then opens the sheet over it. `failedPage` or `turn` names what the person
    /// reports, and otherwise it is the page in front.
    func reportProblem(failedPage: BrowserPage? = nil, turn: BrowserAskTurn? = nil) {
        guard chrome.problemReport == nil else { return }
        chrome.dismissCommandPalette()
        let page = failedPage ?? (turn == nil ? commandPage : nil)
        let spaceID = browser.shownSpace?.id
        var draft = problemReportDraft(page: page, turn: turn)
        guard draft.privacy == .open, let page, !page.showsFailure else {
            chrome.problemReport = draft
            return
        }
        Task {
            let picture = await page.coveredPicture(width: min(page.viewportSize.width, 1_200), for: .anyone)
            guard chrome.problemReport == nil else { return }
            // The Space may have locked or given way to another while the picture was taken.
            if browser.shownSpace?.id == spaceID,
                ProblemReportDraft.Privacy(browser: browser, spaceAccess: spaceAccess) == .open
            {
                draft.attach(picture?.image)
            } else {
                draft = problemReportDraft(page: nil, turn: nil)
            }
            chrome.problemReport = draft
        }
    }

    private func problemReportDraft(page: BrowserPage?, turn: BrowserAskTurn?) -> ProblemReportDraft {
        ProblemReportDraft(
            browser: browser, spaceAccess: spaceAccess, page: page, turn: turn, platform: .macOS,
            layout: BrowserTabLayout.preferred.showsSidebar ? .sidebar : .topBar)
    }
}
