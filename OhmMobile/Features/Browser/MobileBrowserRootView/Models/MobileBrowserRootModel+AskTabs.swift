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
        guard let mention, !browser.isPrivateBrowsing, let space = browser.shownSpace,
            !spaceAccess.isLocked(space)
        else { return [] }
        var taken = Set(attachedTabs.map(\.id))
        if presentation.conversation?.attachesPage == true, let page = askPageContext?.tabID { taken.insert(page) }
        return browser.askTabs(matching: mention.query, lockedSpaceIDs: spaceAccess.lockedSpaceIDs).compactMap {
            guard case .switchToTab(let id) = $0.action, !taken.contains(id) else { return nil }
            return attachableTab(id)
        }
    }

    /// What is written goes by the chat, or by the Space while it has a new one.
    private var composerID: UUID? { shownChat?.id ?? browser.shownSpace?.id }

    /// The tabs that go with the next prompt. Ones attached in another Space
    /// stay out of it.
    var attachedTabs: [TabStateModel] {
        askStore?.attachedTabs(for: composerID).compactMap(attachableTab) ?? []
    }

    // MARK: - Actions

    /// Attaches tab `id` in place of the mention being written.
    func attachMentionedTab(_ id: UUID) {
        guard let mention, attachableTab(id) != nil else { return }
        var draft = presentation.draft
        draft.removeSubrange(mention.range)
        send(.typedPrompt(draft))
        attachTab(id)
    }

    /// Has tab `id` go with the next prompt.
    func attachTab(_ id: UUID) {
        guard let askStore, attachableTab(id) != nil else { return }
        let tabs = askStore.attachedTabs(for: composerID)
        if !tabs.contains(id) { askStore.setAttachedTabs(tabs + [id], for: composerID) }
    }

    func detachTab(_ id: UUID) {
        guard let askStore else { return }
        askStore.setAttachedTabs(askStore.attachedTabs(for: composerID).filter { $0 != id }, for: composerID)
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
