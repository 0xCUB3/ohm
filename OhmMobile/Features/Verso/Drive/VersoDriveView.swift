import SwiftUI

/// The page or app run `run` works in, under the person's finger. Opening it leaves the run at work, as only Take Over
/// takes the page from it. A Mac's whole screen belongs to no run, so it stays in the window's cover.
struct VersoDriveView: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let run: UUID

    @Environment(\.scenePhase) private var scenePhase
    @State private var surfaceID = UUID()
    /// The run whose session came up here, so that one which goes away leads back rather than opening again.
    @State private var drivenRun: UUID?
    @State private var isElsewhere = false

    private var isInFront: Bool { scenePhase == .active }
    /// The run's session, once this window has it.
    private var session: AskLiveSession? {
        guard let ask = model.askStore, ask.activeTakeover?.chatID == run else { return nil }
        return ask.liveSession.flatMap { ask.takeover.isShowing($0, in: model.browser.windowID) ? $0 : nil }
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let ask = model.askStore, let session {
                OrbitAskTakeoverView(
                    session: session, controller: ask.takeover, ask: ask, browser: model.browser,
                    spaceAccess: model.spaceAccess, handsBack: true, onDismiss: leave
                )
                .statusBarHidden().persistentSystemOverlays(.hidden)
            } else {
                ContentUnavailableView {
                    if !isElsewhere { OrbitQuietProgressRing(size: 20) }
                    if isElsewhere { Label("In Use in Another Window", systemImage: "macwindow.on.rectangle") }
                } actions: {
                    Button("Cancel", action: leave).buttonStyle(.glass)
                }
                .background(.black, ignoresSafeAreaEdges: .all)
                .environment(\.colorScheme, .dark)
            }
        }
        .task(id: [run, model.askStore?.liveSession?.id, isInFront ? run : nil]) { await open() }
        .onChange(of: model.askStore?.takeover.phase) { follow($1, after: $0) }
        .onDisappear {
            model.askStore?.setViewedThread(nil, forSurface: surfaceID)
            if let session { model.askStore?.dismiss(session) }
        }
    }

    // MARK: - Actions

    /// Takes the session the person opened, or else opens what the run works in. Another window keeps the one it has.
    private func open() async {
        // The Mac stays quiet about a run that is being driven.
        model.askStore?.setViewedThread(isInFront ? run : nil, forSurface: surfaceID)
        guard isInFront, let ask = model.askStore, let chat = ask.visibleThreadMetadata(run) else { return }
        let isOpen = ask.activeTakeover?.chatID == run
        if let live = ask.liveSession {
            if isOpen { ask.takeover.claim(live, for: model.browser.windowID, isInFront: true) }
            isElsewhere = !ask.takeover.isShowing(live, in: model.browser.windowID)
            if isOpen, !isElsewhere { drivenRun = run }
            if isOpen || isElsewhere { return }
        }
        guard drivenRun != run, let mac = chat.hostDeviceID, let remoteID = chat.remoteSessionID else { return leave() }
        isElsewhere = false
        await ask.takeover.refreshSurfaces(for: run, remoteSessionID: remoteID, hostDeviceID: mac)
        guard !Task.isCancelled else { return }
        let surfaces = ask.takeover.surfaces(for: run, hostDeviceID: mac, remoteSessionID: remoteID)
        if let surface = surfaces.first(where: \.isWorking) ?? surfaces.first {
            ask.openRemoteTakeover(for: surface, in: chat)
        } else {
            ask.openRemoteTakeover(forChat: chat, isManualTakeover: chat.leaseHeldByUser)
        }
    }

    /// Goes back once a live session ends. One paused off screen can be tried again, and a locked Mac's resumes itself.
    private func follow(_ phase: AskLivePhase?, after last: AskLivePhase?) {
        guard session != nil, isInFront, last == .live || last == .switching,
            case .stopped(let problem)? = phase, problem.waitCondition == nil
        else { return }
        model.pages.notices.show(BrowserNotice(message: problem.title, systemImage: problem.symbol))
        leave()
    }

    /// The session ends as the view goes.
    private func leave() { if model.stage == .drive(run) { model.go(.back) } }
}
