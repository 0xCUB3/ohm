import OhmPageProbe
import SwiftUI
import UIKit

struct MobileBrowserWindowScene: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(BrowserSync.self) private var sync: BrowserSync?
    @Environment(OhmIntelligenceHost.self) private var ohm

    private let memoryPressure: BrowserMemoryPressureMonitor

    @State private var runtime = Runtime()
    private let makeModel: @MainActor () -> MobileBrowserWindowSceneModel
    @State private var workspaceKind: WorkspaceKind = .persistent
    /// Whether the window came to this workspace from the other one's tabs, to its own.
    @State private var startsInOverview = false
    @State private var pendingPairInviteURL: URL?

    init(
        id: UUID,
        rootBrowser: BrowserStore,
        permissionCenter: BrowserSitePermissionCenter,
        pageStoreRegistry: MobileBrowserPageStoreRegistry,
        spaceAccess: BrowserSpaceAccessController,
        tabStateArchive: (any BrowserTabStateArchiving)?,
        windowLayouts: BrowserWindowLayouts,
        startupBehavior: StartupBehavior,
        memoryPressure: BrowserMemoryPressureMonitor,
        usesEphemeralWebsiteDataStores: Bool,
        mediaSessions: BrowserMediaSessionStore,
        downloads: MobileBrowserDownloads,
        privateDownloads: MobileBrowserDownloads
    ) {
        self.memoryPressure = memoryPressure
        makeModel = {
            MobileBrowserWindowSceneModel(
                id: id,
                rootBrowser: rootBrowser,
                permissionCenter: permissionCenter,
                pageStoreRegistry: pageStoreRegistry,
                spaceAccess: spaceAccess,
                tabStateArchive: tabStateArchive,
                windowLayouts: windowLayouts,
                startupBehavior: startupBehavior,
                usesEphemeralWebsiteDataStores: usesEphemeralWebsiteDataStores,
                mediaSessionStore: mediaSessions,
                downloads: downloads,
                privateDownloads: privateDownloads
            )
        }
    }

    private var model: MobileBrowserWindowSceneModel { runtime.model(makingWith: makeModel) }

    @MainActor
    private final class Runtime {
        private var built: MobileBrowserWindowSceneModel?

        func model(makingWith make: @MainActor () -> MobileBrowserWindowSceneModel) -> MobileBrowserWindowSceneModel {
            if let built { return built }
            let model = make()
            built = model
            return model
        }
    }

    var body: some View {
        browserSurface
            .background {
                MobileWindowAppearance(
                    colorScheme: workspaceKind.isPrivate ? .dark : BrowserDeviceAppearanceStore.shared.colorScheme,
                    onWindow: { [weak pages = model.pages] window in pages?.boundWindow = window })
            }
            .environment(model.browser.core)
            .environment(model.browser.core.engines)
            .accessibilityElement(children: .contain)
            .task {
                await model.cleanupDeferredWebsiteDataStores()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await model.sweepExpiredTabsWhileActive()
            }
            .onAppear { model.activateWindow() }
            .onDisappear { model.closeWindowRuntime() }
            .onOpenURL(perform: openExternalURL)
            .preference(key: BrowserHandoff.Source.self, value: workspaceKind.isPrivate ? nil : model.pages.activePage)
            .modifier(
                BrowserHandoff(
                    browser: model.browser, access: model.spaceAccess,
                    isActive: scenePhase == .active && !workspaceKind.isPrivate)
            )
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                guard let url = activity.webpageURL, ExternalWebLink.accepts(url) else { return }
                let reference = PageReference(handoff: url)
                Task {
                    guard await model.routeExternalURL(reference?.page ?? url) else { return }
                    show(.persistent)
                    if let reference { BrowserHandoff.resume(reference, in: model.pages, access: model.spaceAccess) }
                }
            }
            .alert(
                pendingPairInviteURL.flatMap { OhmDeviceLinkBridge.inviteHostName(from: $0) }
                    .map { String(localized: "Connect to “\($0)”?") } ?? String(localized: "Connect to this Mac?"),
                isPresented: Binding(
                    get: { pendingPairInviteURL != nil },
                    set: { isPresented in
                        if !isPresented { pendingPairInviteURL = nil }
                    }
                ),
                presenting: pendingPairInviteURL
            ) { url in
                Button(String(localized: "Cancel"), role: .cancel) {
                    pendingPairInviteURL = nil
                }
                Button(String(localized: "Connect")) {
                    pendingPairInviteURL = nil
                    let deviceLink = ohm.activate().deviceLink
                    deviceLink.link(withInvite: url.absoluteString)
                }
            } message: { _ in
                Text(BrowserDeviceLinkAccess.linkingGrants)
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIApplication.didReceiveMemoryWarningNotification
                )
            ) { _ in
                memoryPressure.relieve(.critical)
            }
            .onChange(of: ohm.intelligence?.ask.notificationDestination, initial: true) {
                _, destination in
                guard destination != nil else { return }
                startsInOverview = false
                workspaceKind = .persistent
            }
            .onChange(of: ohm.intelligence?.ask.requestedChatID, initial: true) { _, chatID in
                guard chatID != nil else { return }
                startsInOverview = false
                workspaceKind = .persistent
            }
            .onChange(of: model.browser.selectedSpaceID) { _, spaceID in
                ohm.intelligence?.ask.clearRequestedChatIfLeaving(to: spaceID)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active:
                    model.activateWindow()
                    sync?.refresh()
                case .inactive:
                    startsInOverview = false
                    model.prepareForInactiveScene()
                case .background:
                    startsInOverview = false
                    model.prepareForBackgroundScene()
                    OhmLocalArchiveQueue.flushAllPendingWrites()
                    memoryPressure.relieve(.warning)
                @unknown default:
                    model.prepareForBackgroundScene()
                }
            }
    }

    @ViewBuilder
    private var browserSurface: some View {
        if workspaceKind.isPrivate {
            MobileBrowserRootView(
                browser: model.privateBrowser,
                pages: model.privatePages,
                dataDeleter: model.privatePages,
                transientBrowsing: model.privateTransientBrowsing,
                spaceAccess: model.spaceAccess,
                windowState: model.windowState,
                startupBehavior: .lastActiveTab,
                window: windowContext,
                togglePrivateBrowsing: togglePrivateBrowsing
            )
        } else {
            MobileBrowserRootView(
                browser: model.browser,
                pages: model.pages,
                dataDeleter: model.pageStoreRegistry,
                transientBrowsing: model.transientBrowsing,
                spaceAccess: model.spaceAccess,
                windowState: model.windowState,
                startupBehavior: model.startupBehavior,
                window: windowContext,
                togglePrivateBrowsing: togglePrivateBrowsing,
                openInPrivateBrowsing: openInPrivateBrowsing
            )
        }
    }

    private var windowContext: MobileBrowserWindowContext {
        MobileBrowserWindowContext(
            spaces: model.browser, tabPictures: model.tabPictures, startsInOverview: startsInOverview,
            showTabs: showTabs)
    }

    /// Goes from one workspace's tabs to the other's. The tab overview is the
    /// same in both, so it stays, and only the tabs in it move.
    private func showTabs(at place: MobileTabsPlace) {
        if case .space(let id) = place {
            ohm.intelligence?.ask.clearRequestedChatIfLeaving(to: id)
            model.browser.selectSpace(id)
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            startsInOverview = true
            let next = model.togglePrivateBrowsing(from: workspaceKind)
            if next.isPrivate { ohm.intelligence?.ask.clearRequestedChat() }
            workspaceKind = next
        }
    }

    private func togglePrivateBrowsing() {
        show(model.togglePrivateBrowsing(from: workspaceKind))
    }

    private func openInPrivateBrowsing(_ url: URL) {
        show(model.openInPrivateBrowsing(url, from: workspaceKind))
    }

    private func show(_ kind: WorkspaceKind) {
        if kind.isPrivate { ohm.intelligence?.ask.clearRequestedChat() }
        startsInOverview = false
        withAnimation(modeAnimation) { workspaceKind = kind }
    }

    private func openExternalURL(_ url: URL) {
        if url.scheme?.lowercased() == "ohm", url.host?.lowercased() == "pair" {
            guard pendingPairInviteURL == nil else { return }
            pendingPairInviteURL = url
            return
        }
        if let chatID = AgentRun.chatID(in: url) {
            guard OhmAIFeatures.shared.isEnabled else { return }
            let ask = ohm.activate().ask
            ask.notificationDestination = nil
            ask.requestedChatID = chatID
            if ask.chat(of: chatID) == nil {
                Task { await MobileAgentRuns.current?.syncMissingChat(chatID) }
            }
            startsInOverview = false
            workspaceKind = .persistent
            return
        }
        let link = BrowserSharedLink(handOffURL: url)?.url ?? url
        Task {
            guard await model.routeExternalURL(link) else { return }
            show(.persistent)
        }
    }

    private var modeAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9)
    }
}
