import Foundation

/// The open tabs that go with a prompt beside its page, which the person
/// attaches by writing `@`.
extension MobileBrowserRootModel {
    // MARK: - Variables

    /// The mention being written. The caret is at the end of what is typed.
    private var mention: BrowserAskMention? {
        let draft = askDraft
        return BrowserAskMention(in: draft, caret: draft.utf16.count).flatMap { $0.kind == .tabOrFile ? $0 : nil }
    }

    /// The tabs the mention being written could mean, best first.
    var mentionedTabs: [TabStateModel] {
        guard let mention, !browser.isPrivateBrowsing, let space = askSpace, !spaceAccess.isLocked(space)
        else { return [] }
        var taken = Set(attachedTabs.map(\.id))
        if attachesPage, let page = askPageContext?.tabID { taken.insert(page) }
        guard space.id == browser.shownSpace?.id else {
            return space.tabs.models.filter { tab in
                !taken.contains(tab.id) && attachableTab(tab.id) != nil
                    && (mention.query.isEmpty || tab.displayTitle.localizedStandardContains(mention.query)
                        || tab.url?.localizedStandardContains(mention.query) == true)
            }.sorted { $0.lastActivatedAt > $1.lastActivatedAt }
        }
        return browser.askTabs(matching: mention.query, lockedSpaceIDs: spaceAccess.lockedSpaceIDs)
            .tabs(notAttached: taken).compactMap { attachableTab($0.id) }
    }

    /// The Space whose tabs a prompt may name: that of the run the message field speaks to, or else the one on screen.
    var askSpace: SpaceModel? {
        guard let home = shownChat.flatMap({ askStore?.spaceID(of: $0) }), home != browser.shownSpace?.id
        else { return browser.shownSpace }
        return browser.spaceModel(home)
    }

    /// The tabs that go with the next prompt beside its page. Ones attached in
    /// another Space stay out of it.
    var attachedTabs: [TabStateModel] {
        let page = attachesPage ? askPageContext?.tabID : nil
        return askStore?.attachedTabs(for: askDraftKey).compactMap { $0 == page ? nil : attachableTab($0) } ?? []
    }

    // MARK: - Actions

    /// Attaches tab `id` in place of the mention being written.
    func attachMentionedTab(_ id: UUID) {
        guard let mention, let askStore, attachableTab(id) != nil else { return }
        var draft = askDraft
        draft.removeSubrange(mention.range)
        askDraft = draft
        askWindow.mentions.reset()
        let tabs = askStore.attachedTabs(for: askDraftKey)
        if !tabs.contains(id) { askStore.setAttachedTabs(tabs + [id], for: askDraftKey) }
    }

    func detachTab(_ id: UUID) {
        guard let askStore else { return }
        askStore.setAttachedTabs(askStore.attachedTabs(for: askDraftKey).filter { $0 != id }, for: askDraftKey)
    }

    /// Tabs `ids` as a prompt names them, by the address Super Copy hands out.
    func tabSources(_ ids: [UUID]) -> [BrowserAskPageContext.Source] {
        ids.compactMap { id in
            guard let tab = attachableTab(id), let address = tab.address.map(browser.core.linkToCopy)?.url
            else { return nil }
            return .init(
                id: id, address: address.absoluteString, title: tab.displayTitle, spaceID: askSpace?.id)
        }
    }

    /// Tab `id` when a prompt may name its page: a web page of the Space
    /// it is asked in, and never a private or locked one's.
    func attachableTab(_ id: UUID) -> TabStateModel? {
        guard !browser.isPrivateBrowsing, let space = askSpace, !spaceAccess.isLocked(space),
            let tab = space.shownTab(id), tab.placement.isPersons, tab.nativeView == nil, !tab.isStartPage,
            tab.address?.webScheme != nil
        else { return nil }
        return tab
    }
}
