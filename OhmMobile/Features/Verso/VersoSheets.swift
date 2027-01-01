import SwiftUI

/// The window's one sheet, and a Mac's whole screen over everything. What a run works in is the stage's to show.
struct VersoSheets: ViewModifier {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let dataDeleter: any BrowserSpaceDataDeleting

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(OhmMobileAccentColor.storageKey) private var accentColor = OhmMobileAccentColor.ohm

    private var browser: BrowserStore { model.browser }
    private var pages: MobileBrowserPageStore { model.pages }
    private var spaceAccess: BrowserSpaceAccessController { model.spaceAccess }

    /// The one sheet up, driven directly by `model.presentation.modal`.
    private var sheet: Binding<BrowserPresentation.Sheet?> {
        let shown = model.presentation.sheet
        return Binding(
            get: { if case .sheet(let sheet)? = model.presentation.modal { sheet } else { nil } },
            set: {
                if $0 == nil, let shown, model.presentation.modal == .sheet(shown) {
                    model.send(.dismissed(shown))
                }
            }
        )
    }

    // MARK: - Body

    func body(content: Content) -> some View {
        content
            .sheet(item: sheet) {
                sheetContent(for: $0)
                    .tint(accentColor.tintColor)
                    .environment(\.ohmAccent, accentColor.tintColor ?? .accentColor)
            }
            .fullScreenCover(item: liveSession) { session in
                if let ask {
                    OrbitAskTakeoverView(
                        session: session, controller: ask.takeover, ask: ask, browser: browser,
                        spaceAccess: spaceAccess
                    ) {
                        ask.dismiss(session)
                        if model.presentation.modal == .live(session.id) { model.send(.dismissModal) }
                    }
                    .tint(accentColor.tintColor)
                    .environment(\.ohmAccent, accentColor.tintColor ?? .accentColor)
                    .statusBarHidden()
                    .persistentSystemOverlays(.hidden)
                }
            }
            .onChange(of: ask?.liveSession?.id, initial: true) { syncLiveSession() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { syncLiveSession() } }
    }

    // MARK: - Actions - Live Session

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }

    private var liveSession: Binding<AskLiveSession?> {
        let shownID: UUID? = if case .live(let id)? = model.presentation.modal { id } else { nil }
        return Binding(
            get: {
                guard case .live(let id)? = model.presentation.modal,
                    let session = ask?.liveSession, session.id == id
                else { return nil }
                return session
            },
            set: {
                guard $0 == nil, let shownID, model.presentation.modal == .live(shownID) else { return }
                if let session = ask?.liveSession, session.id == shownID { ask?.dismiss(session) }
                model.send(.dismissModal)
            }
        )
    }

    /// Shows the live session that is this window's: a run's on the stage, and a Mac's screen in a cover of its own.
    private func syncLiveSession() {
        let session = ask?.liveSession
        if case .live(let id)? = model.presentation.modal, id != session?.id { model.send(.dismissModal) }
        guard let ask, let session else { return }
        ask.takeover.claim(session, for: browser.windowID, isInFront: scenePhase == .active)
        guard ask.takeover.isShowing(session, in: browser.windowID) else {
            if model.presentation.modal == .live(session.id) { model.send(.dismissModal) }
            return
        }
        switch session {
        case .handoff(let request):
            model.go(.drive(request.chatID))
            if model.stage != .drive(request.chatID) { ask.dismiss(session) }
        case .screen:
            if model.presentation.modal != .live(session.id) { model.send(.present(.live(session.id))) }
        }
    }

    // MARK: - Actions - Sheets

    @ViewBuilder
    private func sheetContent(for sheet: BrowserPresentation.Sheet) -> some View {
        let dismiss = { model.send(.dismissed(sheet)) }
        switch sheet {
        case .settings(let section):
            OrbitSettingsView(
                browser: browser, spaceAccess: spaceAccess, dataDeleter: dataDeleter, initialSection: section,
                onDismiss: dismiss
            )
            .presentationSizing(.page)
        case .downloads:
            if let space = browser.shownSpace {
                MobileDownloadsView(
                    browser: browser, pages: pages, assignment: BrowserSpaceRuntimeAssignment(space: space),
                    spaceAccess: spaceAccess)
            }
        case .history:
            OrbitMobileLibrarySheet(
                title: "History", prompt: "Search History", notices: pages.notices,
                isLocked: model.selectedSpaceIsLocked, dismiss: dismiss
            ) {
                OrbitMobileHistoryList(model: model, query: $0)
            }
        case .archive:
            OrbitMobileLibrarySheet(
                title: "Archive", prompt: "Search Archive", notices: pages.notices,
                isLocked: model.selectedSpaceIsLocked, dismiss: dismiss
            ) {
                OrbitMobileArchiveList(model: model, query: $0)
            }
        case .adBlocker:
            OrbitMobileAdBlockerSheet(model: model, dismiss: dismiss)
                .presentationDetents([.medium, .large])
        case .customizeToolbar:
            OrbitIPadToolbarSheet(model: model, arrangement: .shared, dismiss: dismiss)
        case .problemReport(let draft):
            OrbitProblemReportSheet(draft: draft) { model.open($0.absoluteString, inNewTab: true) }
                .presentationDetents([.medium, .large])
        }
    }
}
