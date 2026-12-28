import SwiftUI

struct OrbitEmptyWebView: View {
    // MARK: - Variables

    let onOpenCommandPalette: () -> Void
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?

    // MARK: - Body

    var body: some View {
        // Private Browsing has nothing to press; a Start Page answers taps on its own blank parts.
        OrbitStartPageGround()
            .contentShape(.rect)
            .onTapGesture(perform: onOpenCommandPalette)
            .overlay {
                if let model {
                    let isLocked = model.browser.shownSpace.map(model.spaceAccess.isLocked) ?? false
                    if !isLocked {
                        if model.browser.isPrivateBrowsing {
                            ContentUnavailableView("Private Browsing", systemImage: "eyeglasses")
                                .allowsHitTesting(false)
                        } else if let space = model.browser.shownSpace {
                            BrowserStartPage(
                                space: space, access: model.spaceAccess,
                                reopen: { id in
                                    let assignment = BrowserSpaceRuntimeAssignment(space: space)
                                    if model.browser.restoreArchivedTab(id, matching: assignment) {
                                        model.pages.select()
                                    }
                                },
                                openAsk: openAgents,
                                onPerformChatAction: perform,
                                onShowAllChats: openAgents,
                                open: { url in
                                    if model.browser.openAddress(url, in: space.id) { model.pages.select() }
                                },
                                tapBackground: onOpenCommandPalette
                            ) {
                                OrbitStartFavoritesGrid(tabs: space.shownPins, model: model)
                            }
                            .id(space.id)
                        }
                    }
                }
            }
            .accessibilityIdentifier("orbit-empty-canvas")
    }

    // MARK: - Actions - Chats

    private func openAgents() {
        guard let model, model.browser.openAsk() != nil else { return }
        model.pages.select()
    }

    private func perform(_ action: AskChatAction, on chat: BrowserAskThread) {
        guard let model, let ask = ohm?.intelligence?.ask,
            ask.spaceID(of: chat) == model.browser.shownSpace?.id
        else { return }
        switch action {
        case .settle:
            if let notice = Self.settle(chat, in: ask) { model.chrome.showNotice(notice) }
        case .pin: ask.togglePin(chat.id)
        case .copy:
            OrbitAskMarkdownView.copyString(chat.transcript)
            model.chrome.showNotice(.copied)
        case .fork:
            if ask.forkThread(chat.id, select: true) != nil { openAgents() }
        case .markUnread: ask.markUnread(chat.id)
        case .delete: break
        }
    }

    /// Home has no next chat to select. Undo belongs only to this settlement in this Space.
    static func settle(_ chat: BrowserAskThread, in ask: AskSessionStore) -> BrowserNotice? {
        let spaceID = ask.spaceID(of: chat)
        guard ask.settleThread(chat.id), let receipt = ask.threadMetadata(chat.id)?.settledAt else { return nil }
        let undo = BrowserNoticeAction(title: String(localized: "Undo")) { [weak ask] in
            guard let ask, let current = ask.visibleThread(chat.id), !current.isArchived,
                ask.spaceID(of: current) == spaceID, current.settledAt == receipt,
                ask.effectiveLifecycleState(of: current) == .settled
            else { return }
            ask.undoSettle(of: chat)
        }
        return BrowserNotice(message: String(localized: "Settled"), systemImage: "checkmark.circle", action: undo)
    }
}

/// The window's own ground through a light Start Page, as Safari's lets what is behind the window show. A dark one is
/// the page's charcoal alone, since what shows through is lighter than the cards, which are to stand above the page.
struct OrbitStartPageGround: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark { BrowserStartPageCard.ground } else { OrbitWindowGround() }
    }
}

struct OrbitStartFavoritesGrid: View {
    // MARK: - Static Variables

    private static let tileWidth: CGFloat = 84

    // MARK: - Variables

    let tabs: [TabStateModel]
    let model: BrowserRootModel

    // MARK: - Body

    var body: some View {
        let column = GridItem(.adaptive(minimum: Self.tileWidth, maximum: Self.tileWidth), spacing: 10)
        LazyVGrid(columns: [column], spacing: 12) {
            ForEach(tabs) { tab in
                let title = tab.shownTitle(in: model.browser.core.state)
                OrbitStartFavoriteTileView(
                    title: title,
                    cornerRadius: OrbitTokens.favoriteTileRadius,
                    fill: BrowserStartPageCard.surface,
                    borderColor: Color(nsColor: .separatorColor).opacity(0.45),
                    hoveredBorderColor: Color(nsColor: .separatorColor).opacity(0.8),
                    action: {
                        model.browser.selectTab(tab.id)
                        model.pages.select()
                    }
                ) {
                    OrbitTabFaviconView(
                        tab: tab,
                        favicons: model.browser.core.state.favicons,
                        size: 22,
                        cornerRadius: 5
                    )
                }
                .help(title)
            }
        }
        // As many in a row as the window fits, in the middle when there are fewer.
        .frame(maxWidth: CGFloat(tabs.count) * (Self.tileWidth + 10))
    }
}
