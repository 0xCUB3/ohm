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
                    colorScheme: workspaceKind.isPrivate ? .dark : BrowserDeviceAppearanceStore.shared.colorScheme)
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
            .modifier(
                BrowserHandoff(browser: model.browser, access: model.spaceAccess, isActive: scenePhase == .active)
            )
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if let url = activity.webpageURL { openExternalURL(url) }
            }
            .alert(
                String(localized: "Connect to this Mac?"),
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
            } message: { url in
                if let hostName = OhmDeviceLinkBridge.inviteHostName(from: url) {
                    Text("With Sync on, this device and “\(hostName)” keep the same Spaces, saved tabs and history.")
                } else {
                    Text("With Sync on, this device and that Mac keep the same Spaces, saved tabs and history.")
                }
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIApplication.didReceiveMemoryWarningNotification
                )
            ) { _ in
                memoryPressure.relieve(.critical)
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active:
                    model.activateWindow()
                    sync?.refresh()
                case .inactive:
                    model.prepareForInactiveScene()
                case .background:
                    model.prepareForBackgroundScene()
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
                togglePrivateBrowsing: togglePrivateBrowsing
            )
            .environment(\.mobileOpenInPrivateBrowsing) { url in openInPrivateBrowsing(url) }
        }
    }

    private func togglePrivateBrowsing() {
        let destinationMode = model.togglePrivateBrowsing(from: workspaceKind)
        withAnimation(modeAnimation) {
            workspaceKind = destinationMode
        }
    }

    private func openInPrivateBrowsing(_ url: URL) {
        let destinationMode = model.openInPrivateBrowsing(url, from: workspaceKind)
        withAnimation(modeAnimation) {
            workspaceKind = destinationMode
        }
    }

    private func openExternalURL(_ url: URL) {
        if url.scheme?.lowercased() == "ohm", url.host?.lowercased() == "pair" {
            guard pendingPairInviteURL == nil else { return }
            pendingPairInviteURL = url
            return
        }
        if let chatID = AgentRun.chatID(in: url) {
            ohm.activate().ask.requestedChatID = chatID
            workspaceKind = .persistent
            return
        }
        let link = BrowserSharedLink(handOffURL: url)?.url ?? url
        Task {
            guard await model.routeExternalURL(link) else { return }
            withAnimation(modeAnimation) {
                workspaceKind = .persistent
            }
        }
    }

    private var modeAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.9)
    }
}
