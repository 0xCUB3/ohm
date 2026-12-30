import Foundation

extension BrowserPagePool {
    // MARK: - Actions - Space Selection

    /// Entering a Space restores resident cards, but does not open its
    /// remembered unloaded tabs on the person's behalf.
    func selectSpace(accessController: BrowserSpaceAccessController) {
        guard let space = browser.shownSpace, !accessController.isLocked(space) else {
            deactivatePagePresentation()
            return
        }
        if browser.consumeMovedTabActivation() || restoreAutomaticallyFloatedVideo(in: space) {
            select()
            return
        }
        guard let tab = browser.shownTab else {
            leavePagePresentation()
            return
        }
        if requiresStartPageOnEntry(to: space) {
            browser.presentStartPageForSpaceEntry()
            leavePagePresentation()
        } else if tab.surface == .startPage && browser.cards(in: space).count < 2 {
            leavePagePresentation()
        } else {
            select()
        }
    }

    /// An automatic player follows its tab back into the window when its
    /// Space returns, even if the Space remembered a different tab.
    private func restoreAutomaticallyFloatedVideo(in space: SpaceModel) -> Bool {
        guard BrowserAppPreferenceStore.shared.redocksVideoOnFocus,
            let client = BrowserAutomaticPictureInPictureCoordinator.shared.automaticClient,
            client.isPictureInPictureActive, let page = livePages.first(where: { $0.pictureInPicture === client }),
            let source = page.corePage.state, source.windowID == windowID, source.spaceID == space.id,
            let tabID = source.tabID, !runtimeStore.isPresented(tabID, outside: windowID),
            residentPage(
                matching: BrowserTabRuntimeAssignment(
                    tabID: tabID, spaceID: space.id, profileID: space.profileID)) === page
        else { return false }
        return browser.activateSessionTab(tabID, in: space.id)
    }

    /// The retained content strip asks the same question as selection, without
    /// creating a tab or starting a navigation while preparing a neighbor:
    /// whether a card the window shows in `space` is a web page with no
    /// resident page.
    func requiresStartPageOnEntry(to space: SpaceModel) -> Bool {
        browser.cards(in: space).contains { card in
            card.surface == .webPage
                && !containsResidentPage(
                    matching: BrowserTabRuntimeAssignment(tabID: card.id, spaceID: space.id, profileID: space.profileID)
                )
        }
    }

    /// Each Space owns one content surface in the retained strip. A resident
    /// page may be drawn there before activation, but it cannot own focus or
    /// input until selection commits. Locked surfaces never mount live pages.
    func surfacePage(
        for tabID: UUID, in space: SpaceModel, accessController: BrowserSpaceAccessController
    ) -> BrowserPage? {
        guard !accessController.isLocked(space), browser.cards(in: space).contains(where: { $0.id == tabID }) else {
            return nil
        }
        return residentPage(
            matching: BrowserTabRuntimeAssignment(tabID: tabID, spaceID: space.id, profileID: space.profileID))
    }
}
