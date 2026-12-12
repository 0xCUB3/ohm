import AppKit

extension BrowserPagePool {
    // MARK: - Variables

    /// A page of this window that asks to share the screen while the window
    /// shows another tab, as a call asks from its floating window. The window
    /// asks for it over whatever it shows; a page on screen asks over itself.
    var offScreenShareRequest: BrowserPage? {
        livePages.first { page in
            guard page.shareSourceOffer != nil, page.windowRouting?.pool === self,
                let tabID = page.navigationContext?.tabID
            else { return false }
            return !presentedTabIDs.contains(tabID)
        }
    }

    // MARK: - Actions - Screen Sharing

    /// The tab at the other end of the tab sharing `page` takes part in: the
    /// tab it shares, or the tab sharing it. Nil when Ohm does not know it,
    /// as for a capture the picker did not start.
    func tabSharingCounterpart(of page: BrowserPage) -> UUID? {
        let counterpart = livePages.first { candidate in
            (page.isSharingTab && page.sharedTabPageIDs.contains(candidate.corePage.id))
                || (page.isSharedAsTab && candidate.isSharingTab
                    && candidate.sharedTabPageIDs.contains(page.corePage.id))
        }
        return counterpart?.navigationContext?.tabID
    }

    /// The Space whose tabs `asking` offers to share: the Space the window
    /// shows, when the window keeps `asking` for its tab there, as one page
    /// serves a pinned tab in every Space of the group that shares it, even
    /// when another Space opened it. Otherwise the Space that opened the
    /// page, as for a call floating over a Space outside its group.
    func shareSpace(of asking: BrowserPage) -> SpaceModel? {
        guard let space = browser.shownSpace, let tabID = asking.navigationContext?.tabID else {
            return browser.spaceModel(asking.spaceID)
        }
        let shown = BrowserTabRuntimeAssignment(tabID: tabID, spaceID: space.id, profileID: space.profileID)
        return host.page(matching: shown) === asking ? space : browser.spaceModel(asking.spaceID)
    }

    /// Whether `asking` may offer the page `pageID` to share: one whose tab
    /// the sidebar of its share Space lists, so the Spaces of a group, which
    /// share one profile, never offer each other's tabs. A tabless page the
    /// window keeps, as a Quick Window's, is offered as before; a page it
    /// does not keep is not.
    func offersToShare(_ pageID: UUID, from asking: BrowserPage) -> Bool {
        guard let held = livePages.first(where: { $0.corePage.id == pageID }) else { return false }
        guard let tabID = held.navigationContext?.tabID else { return true }
        return sidebarTabs(ofShareSpaceOf: asking).contains { $0.id == tabID }
    }

    /// Where the tab holding the page `pageID` sits in the sidebar of the
    /// Space `asking` shares from, and what the sidebar calls it.
    func shareTabPlacement(ofPage pageID: UUID, from asking: BrowserPage) -> BrowserShareSourceOffer.TabPlacement? {
        guard let held = livePages.first(where: { $0.corePage.id == pageID }),
            let tabID = held.navigationContext?.tabID
        else { return nil }
        let tabs = sidebarTabs(ofShareSpaceOf: asking)
        guard let position = tabs.firstIndex(where: { $0.id == tabID }) else { return nil }
        return BrowserShareSourceOffer.TabPlacement(position: position, name: tabs[position].shownTitle)
    }

    /// Brings the window forward for a share request one of its pages makes
    /// while another window or app is in front: the person just asked from
    /// Ohm, as from a call's floating window, and the question waits in
    /// this window.
    func revealShareRequest() {
        guard let window = presentationWindow, !(NSApp.isActive && window.isKeyWindow) else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// The tabs the sidebar of the Space `asking` shares from lists: the
    /// pinned tabs it shows, which are its group's while the group shares
    /// them, then its other tabs. A Sub-Space's own pinned tabs stay out
    /// while its group's show.
    private func sidebarTabs(ofShareSpaceOf asking: BrowserPage) -> [TabStateModel] {
        guard let space = shareSpace(of: asking) else { return [] }
        return space.shownPins + space.tabs.models.filter { $0.placement != .pinned }
    }
}
