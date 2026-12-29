import UIKit

extension MobileBrowserRootModel {
    // MARK: - Actions - Problem Report

    /// Freezes what the window shows, then opens the sheet over it. `failedPage` or `turn` names what the person
    /// reports, and otherwise it is the shown page. Only the Mac can paint over a page's secret fields, so no picture
    /// goes along here.
    func reportProblem(failedPage: MobileBrowserPage? = nil, turn: BrowserAskTurn? = nil) {
        let draft = ProblemReportDraft(
            browser: browser, spaceAccess: spaceAccess, page: failedPage ?? (turn == nil ? selectedPage : nil),
            turn: turn, platform: UIDevice.current.userInterfaceIdiom == .pad ? .iPadOS : .iOS,
            layout: !isWide ? .compact : showsSidebar ? .sidebar : .topBar)
        send(.present(.problemReport(draft)))
    }
}
