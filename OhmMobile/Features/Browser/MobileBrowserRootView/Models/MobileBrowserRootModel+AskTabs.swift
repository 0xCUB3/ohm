import Foundation

/// The open tabs that go with a prompt beside its page, which the person
/// attaches by writing `@`.
extension MobileBrowserRootModel {
    // MARK: - Variables

    /// The mention being written. The caret is at the end of what is typed.
    private var mention: BrowserAskMention? {
        let draft = presentation.draft
        return BrowserAskMention(in: draft, caret: draft.utf16.count).flatMap { $0.kind == .tabOrFile ? $0 : nil }
    }

    /// The tabs the mention being written could mean, best first.
    var mentionedTabs: [TabStateModel] {
        guard let mention else { return [] }
        var taken = Set(attachedTabs.map(\.id))
        if presentation.conversation?.attachesPage == true, let page = askPageContext?.tabID { taken.insert(page) }
        return browser.askTabs(matching: mention.query, lockedSpaceIDs: spaceAccess.lockedSpaceIDs).compactMap {
            guard case .switchToTab(let id) = $0.action, !taken.contains(id) else { return nil }
            return attachableTab(id)
        }
    }

    /// The tabs that go with the next prompt. Ones attached in another Space
    /// stay out of it.
    var attachedTabs: [TabStateModel] {
        askStore?.attachedTabs(for: shownChat?.id).compactMap(attachableTab) ?? []
    }

    // MARK: - Actions

    /// Attaches tab `id` in place of the mention being written.
    func attachMentionedTab(_ id: UUID) {
        guard let askStore, let mention, attachableTab(id) != nil else { return }
        var draft = presentation.draft
        draft.removeSubrange(mention.range)
        send(.typedPrompt(draft))
        let tabs = askStore.attachedTabs(for: shownChat?.id)
        if !tabs.contains(id) { askStore.setAttachedTabs(tabs + [id], for: shownChat?.id) }
    }

    func detachTab(_ id: UUID) {
        guard let askStore else { return }
        askStore.setAttachedTabs(askStore.attachedTabs(for: shownChat?.id).filter { $0 != id }, for: shownChat?.id)
    }

    /// Gives a chat that starts now the tabs attached for it, and leaves any
    /// of another Space's where they were.
    func moveAttachedTabs(to threadID: UUID, in askStore: AskSessionStore) {
        let waiting = askStore.attachedTabs(for: nil)
        let mine = waiting.filter { attachableTab($0) != nil }
        guard !mine.isEmpty else { return }
        askStore.setAttachedTabs(mine, for: threadID)
        askStore.setAttachedTabs(waiting.filter { !mine.contains($0) }, for: nil)
    }

    /// Tabs `ids` as a prompt names them, by the address Super Copy hands out.
    func tabSources(_ ids: [UUID]) -> [BrowserAskPageContext.Source] {
        ids.compactMap { id in
            guard let tab = attachableTab(id), let address = tab.address.map(browser.core.linkToCopy)?.url
            else { return nil }
            return .init(
                id: id, address: address.absoluteString, title: tab.displayTitle, spaceID: browser.shownSpace?.id)
        }
    }

    /// Tab `id` when a prompt may name its page: a web page of the shown
    /// Space, and never a private or locked one's.
    private func attachableTab(_ id: UUID) -> TabStateModel? {
        guard !browser.isPrivateBrowsing, let space = browser.shownSpace, !spaceAccess.isLocked(space),
            let tab = space.shownTab(id), tab.placement.isPersons, tab.nativeView == nil, !tab.isStartPage,
            tab.address?.webScheme != nil
        else { return nil }
        return tab
    }
}
