import AppKit
import Foundation
import OSLog
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Synchronization

/// Shared live-stream session state for both `OhmTakeoverHost` and `OhmScreenShareHost`.
/// Owns input serialization, focus tracking, geometry updates, response building, and immediate access-loss halt.
@MainActor
final class OhmLiveStream {
    // MARK: - Variables

    let id: UUID
    let input = OhmTakeoverInput()
    let target: OhmTakeoverInput.Target
    let capture: OhmTakeoverCapture
    let fastState = OhmTakeoverCapture.FastMediaState()
    var generation: Int
    var lastHeartbeat = ContinuousClock.Instant.now
    var lastContentSize: CGSize
    private(set) var isApplying = false
    private(set) var focus: OhmTakeoverFocus?
    private var applyWaiters: [CheckedContinuation<Void, Never>] = []
    private var revocationTask: Task<Void, Never>?
    private var isClosed = false
    private let resolveSize: @MainActor () -> CGSize
    private let resolveSite: @MainActor () -> (host: String?, origin: String?, supportsCredentialFill: Bool)

    // MARK: - Initializers

    init(
        id: UUID, generation: Int = 1, target: OhmTakeoverInput.Target, capture: OhmTakeoverCapture,
        resolveSize: (@MainActor () -> CGSize)? = nil,
        resolveSite: (@MainActor () -> (host: String?, origin: String?, supportsCredentialFill: Bool))? = nil
    ) {
        self.id = id
        self.generation = generation
        self.target = target
        self.capture = capture
        let sizeFn = resolveSize ?? { Self.defaultContentSize(of: target) }
        self.resolveSize = sizeFn
        self.resolveSite = resolveSite ?? { Self.defaultSite(of: target) }
        self.lastContentSize = sizeFn()
        fastState.setGeneration(generation)
        guard case .browserPage(let page) = target else { return }
        let focus = OhmTakeoverFocus(
            document: { page.committedNavigationCount },
            look: { [input] in await input.focusedField(on: .browserPage(page)) })
        // The viewer opens its keyboard for a field, so the news doesn't wait for the page to look different.
        focus.onChange = { [weak self, weak capture] in
            guard let self else { return }
            self.fastState.setFocused(self.focus?.current != nil)
            capture?.requestKeyFrame()
        }
        self.focus = focus
    }

    // MARK: - Actions - Shared Helpers

    static func unlockedShareableSpaces(
        in core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> [SpaceModel] {
        core.state.workspaces.values
            .filter { $0.kind.keepsAppPreferences && !$0.kind.isPrivate }
            .flatMap(\.spaces.models)
            .filter { !spaceAccess.isLocked($0) }
    }

    static func defaultContentSize(of target: OhmTakeoverInput.Target) -> CGSize {
        switch target {
        case .display(let display): return CGDisplayBounds(display).size
        case .appWindow(let window):
            let s = window.boundsNow.size
            return s.width >= 100 && s.height >= 100 ? s : CGSize(width: 1024, height: 700)
        case .device(let device): return device.size
        case .browserPage(let page):
            let s = page.viewportSize
            return s.width >= 320 && s.height >= 240 ? s : CGSize(width: 1280, height: 800)
        }
    }

    static func defaultSite(of target: OhmTakeoverInput.Target) -> (
        host: String?, origin: String?, supportsCredentialFill: Bool
    ) {
        guard case .browserPage(let page) = target else { return (nil, nil, false) }
        let url = page.live.documentURL
        return (url?.host(), url.flatMap(CredentialOrigin.init(url:))?.description, true)
    }

    // MARK: - Actions - State

    func checkSize() {
        let size = resolveSize()
        guard size != lastContentSize else { return }
        lastContentSize = size
        generation += 1
        fastState.setGeneration(generation)
        capture.requestKeyFrame()
    }

    /// What an update that was taken answers, without asking the page anything.
    func accepted() -> TakeoverUpdateResponse {
        let field = focus?.current
        let blocked = input.isSecureInputBlocked(on: target)
        let site = resolveSite()
        return TakeoverUpdateResponse(
            accepted: true, geometryGeneration: generation, textInputFocused: field != nil,
            textInputPoint: field?.point, textInputRect: field?.rect, textInputKind: field?.kind,
            textInputHasUsername: field?.hasUsername, textInputHasPassword: field?.hasPassword,
            textInputBlocked: blocked ? true : nil, siteHost: site.host, siteOrigin: site.origin,
            supportsCredentialFill: site.supportsCredentialFill ? true : nil)
    }

    /// Serializes concurrent input batches strictly in arrival order (baton passing) instead of dropping events.
    func withSerializedInput<T>(_ body: () async -> T) async -> T {
        if isApplying {
            await withCheckedContinuation { applyWaiters.append($0) }
        } else {
            isApplying = true
        }
        defer {
            if !applyWaiters.isEmpty {
                applyWaiters.removeFirst().resume()
            } else {
                isApplying = false
            }
        }
        return await body()
    }

    // MARK: - Actions - Video & Revocation

    /// Starts this stream's own media session. Nil when it couldn't start or the stream closed meanwhile.
    func startMedia(
        for peer: PeerContext, purpose: MediaPurpose, requestedMaxFPS: Int?,
        permitsPicture: @escaping @Sendable () -> Bool = { true }, onClosed: @escaping @Sendable () -> Void
    ) async -> MediaSessionOffer? {
        await capture.startMediaSession(
            for: peer, purpose: purpose, requestedMaxFPS: requestedMaxFPS, fastState: fastState,
            permitsPicture: permitsPicture, onClosed: onClosed)
    }

    /// Immediately halts the video when any observed authorization condition flips (e.g. Space lock).
    func observeAccess(
        allowed: @escaping @MainActor () -> Bool,
        onRevoked: @escaping @MainActor () -> Void
    ) {
        revocationTask?.cancel()
        revocationTask = Task { [weak self] in
            while let self, !Task.isCancelled, !self.isClosed {
                let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let ok = withObservationTracking {
                    allowed()
                } onChange: {
                    continuation.yield()
                    continuation.finish()
                }
                guard ok else {
                    self.haltMedia()
                    onRevoked()
                    return
                }
                for await _ in stream { break }
            }
        }
    }

    private func haltMedia() {
        fastState.revoke()
        capture.closeMedia()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        revocationTask?.cancel()
        revocationTask = nil
        haltMedia()
        focus?.stop()
        input.releaseHeldInputs(on: target)
        capture.stop()
        let waiters = applyWaiters
        applyWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

/// Host-side coordinator for remote Live Page takeover and per-thread remote agent surfaces.
/// Enforces `LinkedTakeoverGate` on every open, input batch, disconnect, lock, and completion,
/// and streams video strictly over a media session of its own.
@MainActor
final class OhmTakeoverHost {
    // MARK: - Actions - Authorization

    // gdp: law Replaced sessions cannot act: result implies sameSession
    // gdp: law Locked or revoked targets cannot act: result implies (permitted && shareable && owned)
    static func permitsAccess(sameSession: Bool, permitted: Bool, shareable: Bool, owned: Bool) -> Bool {
        return sameSession && permitted && shareable && owned
    }

    // MARK: - Types

    @MainActor
    private struct ResolvedTarget {
        enum Source {
            case tab(tabID: UUID, spaceID: UUID, page: BrowserPage)
            case app(usedApp: OhmUsedApp, window: OhmMacComputerWindow)
            case device(OhmTakeoverDevice)
        }

        let source: Source
        let siteHost: String
        let title: String

        var kind: RemoteAgentSurface.Kind {
            switch source {
            case .tab: .tab
            case .app: .app
            case .device: .device
            }
        }
        var contentSize: CGSize {
            switch source {
            case .tab(_, _, let page):
                let s = page.viewportSize
                return s.width >= 320 && s.height >= 240 ? s : CGSize(width: 1280, height: 800)
            case .app(_, let window):
                let s = window.boundsNow.size
                return s.width >= 100 && s.height >= 100 ? s : CGSize(width: 1024, height: 700)
            case .device(let device): return device.size
            }
        }
        /// The site shown now. A sign-in often moves on from the one it opened with.
        var currentSiteHost: String {
            guard case .tab(_, _, let page) = source else { return siteHost }
            return page.live.documentURL?.host() ?? siteHost
        }
        var currentSiteOrigin: String? {
            guard case .tab(_, _, let page) = source else { return nil }
            return page.live.documentURL.flatMap(CredentialOrigin.init(url:))?.description
        }
        var supportsCredentialFill: Bool {
            if case .tab = source { return true }
            return false
        }
        var captureSource: OhmTakeoverCapture.Source {
            switch source {
            case .tab(_, _, let page): .browserPage(page)
            case .app(let usedApp, let window): .appWindow(usedApp, window)
            case .device(let device): .device(device)
            }
        }
        var inputTarget: OhmTakeoverInput.Target {
            switch source {
            case .tab(_, _, let page): .browserPage(page)
            case .app(_, let window): .appWindow(window)
            case .device(let device): .device(device)
            }
        }
    }

    @MainActor
    private final class ActiveSession {
        let chatID: UUID
        let turnID: UUID?
        let approvalID: UUID?
        let isWaitingApproval: Bool
        let peer: PeerContext
        var gate: LinkedTakeoverGate
        let target: ResolvedTarget
        let stream: OhmLiveStream
        /// Whether the chat still had its simulator when last asked. Only the device controller knows.
        var holdsDevice = true
        var watchdogTask: Task<Void, Never>?

        var takeoverID: UUID { stream.id }
        var geometryGeneration: Int { stream.generation }
        var capture: OhmTakeoverCapture { stream.capture }
        var input: OhmTakeoverInput { stream.input }
        var lastHeartbeat: ContinuousClock.Instant {
            get { stream.lastHeartbeat }
            set { stream.lastHeartbeat = newValue }
        }

        init(
            takeoverID: UUID, chatID: UUID, turnID: UUID?, approvalID: UUID?, isWaitingApproval: Bool,
            peer: PeerContext, gate: LinkedTakeoverGate, target: ResolvedTarget, capture: OhmTakeoverCapture
        ) {
            self.chatID = chatID
            self.turnID = turnID
            self.approvalID = approvalID
            self.isWaitingApproval = isWaitingApproval
            self.peer = peer
            self.gate = gate
            self.target = target
            self.stream = OhmLiveStream(
                id: takeoverID, target: target.inputTarget, capture: capture,
                resolveSize: { [weak capture] in
                    if case .device(let device) = target.source { return device.size(isWide: capture?.deviceIsWide) }
                    return target.contentSize
                },
                resolveSite: {
                    (target.currentSiteHost, target.currentSiteOrigin, target.supportsCredentialFill)
                })
        }

        func checkSize() { stream.checkSize() }
        func accepted() -> TakeoverUpdateResponse { stream.accepted() }
    }

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let bridge: OhmDeviceLinkBridge
    private let sessions: OhmLiveSessions
    private let ask: @MainActor () -> AskSessionStore?
    private weak var server: DeviceLinkHostServer?
    private var active: ActiveSession?
    /// Stable opaque UUID tokens for used apps and simulators so raw PIDs, CGWindowIDs and UDIDs never leave the Mac.
    private var surfaceTokens: [String: UUID] = [:]

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, bridge: OhmDeviceLinkBridge, sessions: OhmLiveSessions,
        ask: @escaping @MainActor () -> AskSessionStore?
    ) {
        self.application = application
        self.bridge = bridge
        self.sessions = sessions
        self.ask = ask
    }

    // MARK: - Actions - Capability

    func attach(server: DeviceLinkHostServer) -> TakeoverLinkCapability {
        self.server = server
        return TakeoverLinkCapability(
            onListSurfaces: { [weak self] request, peer in
                await self?.listSurfaces(request, peer: peer) ?? RemoteAgentSurfacesResponse(surfaces: [])
            },
            onCloseSurface: { [weak self] request, peer in
                await self?.closeSurface(request, peer: peer) ?? false
            },
            onWatchPreviews: { [weak self] request, peer in
                await self?.watchPreviews(request, peer: peer) ?? false
            },
            onOpen: { [weak self] request, peer in
                guard let self else { throw DeviceLinkError.transportClosed }
                return try await self.open(request, peer: peer)
            },
            onUpdate: { [weak self] request, peer in
                await self?.update(request, peer: peer)
                    ?? TakeoverUpdateResponse(accepted: false, geometryGeneration: 0)
            },
            onSubmitCode: { [weak self] request, peer in
                await self?.submitCode(request, peer: peer)
                    ?? TakeoverSubmitCodeResponse(accepted: false, errorMessage: "Host unavailable.")
            },
            onStop: { [weak self] request, peer in await self?.stop(request, peer: peer) ?? false })
    }

    // MARK: - Actions - Remote Agent Surfaces

    private func listSurfaces(
        _ request: RemoteAgentSurfacesRequest, peer: PeerContext
    ) async -> RemoteAgentSurfacesResponse {
        guard await isSessionCurrent(for: peer), let (store, thread) = shareableThread(request.chatID, for: peer) else {
            return RemoteAgentSurfacesResponse(surfaces: [])
        }
        let workedTabIDs = Set(store.previewTabIDs[thread.id] ?? [])
        let usedApps = OhmUsedApps.shared.apps(of: thread.id)
        let core = application.browser.core

        func preview(_ source: OhmTakeoverCapture.Source?) async -> Data? {
            guard request.includePreviews, let source else { return nil }
            return await OhmTakeoverCapture.snapshotPreview(for: source)
        }
        struct CapturedTab {
            let spaceID: UUID
            let tabID: UUID
            let url: String?
            let previewJPEG: Data?
        }
        struct CapturedApp {
            let appID: String
            let surface: RemoteAgentSurface
        }

        var capturedTabs: [CapturedTab] = []
        var capturedApps: [CapturedApp] = []
        for space in unlockedShareableSpaces() {
            for tab in space.tabs.models
            where OhmOhmBrowserBridge.showsWebPage(tab)
                && (tab.agentID == thread.id || workedTabIDs.contains(tab.id))
            {
                let capturedURL = tab.url
                let page =
                    request.includePreviews
                    ? application.pages.residentPage(
                        matching: .init(tabID: tab.id, spaceID: space.id, profileID: space.profileID)) : nil
                let previewJPEG = await preview(page.map { .browserPage($0) })
                // Revalidate authorization, Space lock, Private Browsing, and tab ownership after async capture.
                guard await isSessionCurrent(for: peer),
                    let (liveStore, liveThread) = shareableThread(request.chatID, for: peer)
                else {
                    return RemoteAgentSurfacesResponse(surfaces: [])
                }
                let liveWorkedTabIDs = Set(liveStore.previewTabIDs[liveThread.id] ?? [])
                guard let liveSpace = unlockedShareableSpaces().first(where: { $0.id == space.id }),
                    let liveTab = liveSpace.tabs.models.first(where: {
                        $0.id == tab.id && OhmOhmBrowserBridge.showsWebPage($0) && $0.url == capturedURL
                            && ($0.agentID == liveThread.id || liveWorkedTabIDs.contains($0.id))
                    })
                else { continue }
                capturedTabs.append(
                    CapturedTab(spaceID: space.id, tabID: liveTab.id, url: capturedURL, previewJPEG: previewJPEG))
            }
        }
        for app in usedApps {
            // One that failed to launch, or closed its windows, has nothing to open.
            guard let window = app.window else { continue }
            let previewJPEG = await preview(.appWindow(app, window))
            // Revalidate authorization, Space lock, Private Browsing, and app association after async capture.
            guard await isSessionCurrent(for: peer),
                let (_, liveThread) = shareableThread(request.chatID, for: peer)
            else {
                return RemoteAgentSurfacesResponse(surfaces: [])
            }
            guard
                let liveApp = OhmUsedApps.shared.apps(of: liveThread.id).first(where: { $0.id == app.id }),
                liveApp.window != nil
            else { continue }
            let surface = RemoteAgentSurface(
                id: tokenForApp(liveApp), kind: .app, title: liveApp.app.name, siteHost: nil, urlString: nil,
                bundleID: liveApp.app.bundleID, isWorking: liveApp.phase == .working, isAgentTab: false,
                previewJPEG: previewJPEG)
            capturedApps.append(CapturedApp(appID: liveApp.id, surface: surface))
        }
        struct CapturedDevice {
            let deviceID: String
            let surface: RemoteAgentSurface
        }
        var capturedDevices: [CapturedDevice] = []
        let devices = request.acceptsDevices == true ? await Self.devices(of: thread.id) : []
        for device in devices {
            let previewJPEG = await preview(.device(OhmTakeoverDevice(device, viewer: "")))
            // Revalidate authorization, Space lock and Private Browsing after async capture.
            guard await isSessionCurrent(for: peer),
                let (_, liveThread) = shareableThread(request.chatID, for: peer)
            else {
                return RemoteAgentSurfacesResponse(surfaces: [])
            }
            let surface = RemoteAgentSurface(
                id: token(forDevice: device.id), kind: .device, title: device.name,
                siteHost: [device.platform.systemName, device.osVersion].compactMap(\.self).joined(separator: " "),
                bundleID: device.platform.rawValue, isWorking: liveThread.isRunning, previewJPEG: previewJPEG)
            capturedDevices.append(CapturedDevice(deviceID: device.id, surface: surface))
        }
        let finalDeviceIDs = devices.isEmpty ? [] : Set(await Self.devices(of: thread.id).map(\.id))
        // Final batch revalidation so earlier previews are dropped if their Space locked, URL changed, or ownership changed during later captures.
        guard await isSessionCurrent(for: peer),
            let (finalStore, finalThread) = shareableThread(request.chatID, for: peer)
        else {
            return RemoteAgentSurfacesResponse(surfaces: [])
        }
        let finalSpaces = Dictionary(uniqueKeysWithValues: unlockedShareableSpaces().map { ($0.id, $0) })
        let finalWorkedTabIDs = Set(finalStore.previewTabIDs[finalThread.id] ?? [])
        let finalAppIDs = Set(OhmUsedApps.shared.apps(of: finalThread.id).filter { $0.window != nil }.map(\.id))
        var surfaces: [RemoteAgentSurface] = []
        surfaces.reserveCapacity(capturedDevices.count + capturedTabs.count + capturedApps.count)
        // A chat keeps its simulator for as long as it works in it, and the tabs beside it are often only looked up.
        surfaces += capturedDevices.filter { finalDeviceIDs.contains($0.deviceID) }.map(\.surface)
        for item in capturedTabs {
            guard let space = finalSpaces[item.spaceID],
                let tab = space.tabs.models.first(where: {
                    $0.id == item.tabID && OhmOhmBrowserBridge.showsWebPage($0) && $0.url == item.url
                        && ($0.agentID == finalThread.id || finalWorkedTabIDs.contains($0.id))
                })
            else { continue }
            // A call may have finished while the other previews were captured.
            let rawURL = tab.url.flatMap(URL.init(string:))
            let copiedURL = rawURL.flatMap { core.linkToCopy($0, title: tab.displayTitle).url }
            let host = copiedURL?.host() ?? rawURL?.host() ?? ""
            surfaces.append(
                RemoteAgentSurface(
                    id: tab.id, kind: .tab,
                    title: tab.displayTitle.isEmpty ? (host.isEmpty ? "Page" : host) : tab.displayTitle,
                    siteHost: host.isEmpty ? nil : host, urlString: copiedURL?.absoluteString,
                    isWorking: finalStore.isWorking(on: tab.id, in: finalThread),
                    isAgentTab: tab.placement == .agent, previewJPEG: item.previewJPEG))
        }
        for item in capturedApps where finalAppIDs.contains(item.appID) {
            surfaces.append(item.surface)
        }
        return RemoteAgentSurfacesResponse(surfaces: surfaces)
    }

    private func watchPreviews(_ request: PreviewWatchRequest, peer: PeerContext) async -> Bool {
        if request.entries.isEmpty {
            OhmPagePreviewCoordinator.shared.updateRemoteChat(
                peerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID, chatID: request.chatID,
                entries: [], resolve: { _ in nil })
            return true
        }
        guard await isSessionCurrent(for: peer), shareableThread(request.chatID, for: peer) != nil else {
            OhmPagePreviewCoordinator.shared.updateRemoteChat(
                peerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID, chatID: request.chatID,
                entries: [], resolve: { _ in nil })
            return false
        }
        let devices = await Self.devices(of: request.chatID)
        guard await isSessionCurrent(for: peer), let (store, thread) = shareableThread(request.chatID, for: peer) else {
            return false
        }
        let workedTabIDs = Set(store.previewTabIDs[thread.id] ?? [])
        let usedApps = OhmUsedApps.shared.apps(of: thread.id)
        let spaces = unlockedShareableSpaces()
        let deviceMap = Dictionary(devices.map { (token(forDevice: $0.id), $0) }) { first, _ in first }

        let emitPreview: @MainActor (PreviewImageEvent) async -> Bool = { [weak self] preview in
            guard let self, let server = self.server,
                let wire = try? TakeoverWire.encodePreview(preview)
            else { return false }
            return await server.emitUnicastEvent(
                wire, toPeerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID,
                requiredScope: .approve, requiresRemoteTakeover: true)
        }

        OhmPagePreviewCoordinator.shared.updateRemoteChat(
            peerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID, chatID: request.chatID,
            entries: request.entries
        ) { [weak self] surfaceID in
            guard let self else { return nil }
            for space in spaces {
                if let tab = space.tabs.models.first(where: {
                    $0.id == surfaceID && OhmOhmBrowserBridge.showsWebPage($0)
                        && ($0.agentID == thread.id || workedTabIDs.contains($0.id))
                }),
                    let page = self.application.pages.residentPage(
                        matching: .init(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
                {
                    let tabID = tab.id
                    let spaceID = space.id
                    return (
                        pageID: page.enginePage.id,
                        target: .init(
                            source: .browserPage(page),
                            validate: { [weak self] in
                                guard let self, await self.isSessionCurrent(for: peer),
                                    let (liveStore, liveThread) = self.shareableThread(request.chatID, for: peer)
                                else { return false }
                                let liveWorked = Set(liveStore.previewTabIDs[liveThread.id] ?? [])
                                return self.unlockedShareableSpaces().first(where: { $0.id == spaceID })?.tabs.models
                                    .contains(where: {
                                        $0.id == tabID && OhmOhmBrowserBridge.showsWebPage($0)
                                            && ($0.agentID == liveThread.id || liveWorked.contains($0.id))
                                    }) == true
                            },
                            emit: emitPreview)
                    )
                }
            }
            if let app = usedApps.first(where: { self.tokenForApp($0) == surfaceID }), let window = app.window {
                let appID = app.id
                return (
                    pageID: nil,
                    target: .init(
                        source: .appWindow(app, window),
                        validate: { [weak self] in
                            guard let self, await self.isSessionCurrent(for: peer),
                                let (_, liveThread) = self.shareableThread(request.chatID, for: peer)
                            else { return false }
                            return OhmUsedApps.shared.apps(of: liveThread.id).contains {
                                $0.id == appID && $0.window != nil
                            }
                        },
                        emit: emitPreview)
                )
            }
            if let device = deviceMap[surfaceID] {
                let deviceID = device.id
                return (
                    pageID: nil,
                    target: .init(
                        source: .device(OhmTakeoverDevice(device, viewer: "")),
                        validate: { [weak self] in
                            guard let self, await self.isSessionCurrent(for: peer),
                                self.shareableThread(request.chatID, for: peer) != nil
                            else { return false }
                            return await Self.devices(of: request.chatID).contains { $0.id == deviceID }
                        },
                        emit: emitPreview)
                )
            }
            return nil
        }
        return true
    }

    private func closeSurface(_ request: RemoteCloseSurfaceRequest, peer: PeerContext) async -> Bool {
        let devices = await Self.devices(of: request.chatID)
        guard await isSessionCurrent(for: peer) else { return false }
        guard let (_, thread) = shareableThread(request.chatID, for: peer) else { return false }
        for space in unlockedShareableSpaces() {
            if let tab = space.tabs.models.first(where: {
                $0.id == request.surfaceID && $0.placement == .agent && $0.agentID == thread.id
            }) {
                endActiveIf {
                    if case .tab(let id, _, _) = $0.source { return id == tab.id }
                    return false
                }
                application.browser.closeSessionTab(tab.id, in: space.id)
                return true
            }
        }
        if let device = devices.first(where: { token(forDevice: $0.id) == request.surfaceID }) {
            endActiveIf {
                if case .device(let shown) = $0.source { return shown.id == device.id }
                return false
            }
            // It only stops being the chat's. One Ohm started shuts down later, unless the chat goes back to it.
            await OhmDeviceController.shared.releaseLease(deviceID: device.id, owner: Self.deviceOwner(thread.id))
            return true
        }
        guard let app = OhmUsedApps.shared.apps(of: thread.id).first(where: { tokenForApp($0) == request.surfaceID })
        else { return false }
        endActiveIf {
            if case .app(let activeApp, _) = $0.source { return activeApp.id == app.id }
            return false
        }
        OhmUsedApps.shared.remove(app)
        return true
    }

    // MARK: - Actions - Takeover Lifecycle

    private func open(_ request: TakeoverOpenRequest, peer: PeerContext) async throws -> TakeoverOpenResponse {
        guard let server else { throw DeviceLinkError.transportClosed }
        guard (request.mediaVersion ?? 0) >= MediaWire.version else {
            throw DeviceLinkError.requestFailed("Update Ohm on this device to open Live Page.")
        }
        let devices = await Self.devices(of: request.target.chatID)
        guard let store = ask(), let thread = store.thread(request.target.chatID), thread.hostDeviceID == nil else {
            throw DeviceLinkError.requestFailed("That chat isn’t available on this Mac.")
        }
        let previous = active
        let isPrivateOrLocked = !isShareable(thread)
        let resolved = resolveTarget(request.target, in: thread, store: store, devices: devices)
        let gate = await openGate(
            for: peer, on: server, isPrivate: application.browser.isPrivateBrowsing || isPrivateOrLocked,
            isLocked: isPrivateOrLocked, owned: resolved != nil)
        guard let gate, let resolved, active === previous, shareableThread(thread.id, for: peer) != nil else {
            throw DeviceLinkError.requestFailed("This page or app window isn’t available for remote Live Page.")
        }
        let takeoverID = UUID()
        let capture = OhmTakeoverCapture(
            source: resolved.target.captureSource, maxWidth: CGFloat(request.viewportWidth),
            maxHeight: CGFloat(request.viewportHeight), audience: .personSigningIn)
        if let previous { await endSession(previous, reason: .sessionReplaced) }
        guard await holdDevice(of: resolved.target, for: thread.id), await isSessionCurrent(for: peer), active == nil,
            shareableThread(thread.id, for: peer) != nil
        else {
            capture.stop()
            await releaseDevice(of: resolved.target)
            throw DeviceLinkError.transportClosed
        }
        let session = ActiveSession(
            takeoverID: takeoverID, chatID: thread.id, turnID: thread.turns.last?.id,
            approvalID: resolved.approvalID, isWaitingApproval: resolved.isWaitingApproval,
            peer: peer, gate: gate, target: resolved.target, capture: capture)
        guard capture.isActive, isTargetStillValid(session) else {
            capture.stop()
            await releaseDevice(of: resolved.target)
            throw DeviceLinkError.transportClosed
        }
        if case .tab(_, _, let page) = session.target.source { page.isWatchedRemotely = true }
        active = session
        sessions.begin(takeoverID) { [weak self, weak session] in
            Task { @MainActor in if let session { await self?.endSession(session, reason: .sessionReplaced) } }
        }
        if case .app = session.target.source { session.input.watchLocalInput() }

        showHostNotice(for: session)
        startWatchdog(for: session)
        capture.onFailure = { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session, self.active === session else { return }
                await self.endSession(session, reason: .hostStopped)
            }
        }
        let offer = await session.stream.startMedia(
            for: peer, purpose: .livePage, requestedMaxFPS: request.maxFPS,
            onClosed: { [weak self, weak session] in
                Task { @MainActor in
                    guard let self, let session, self.active === session else { return }
                    await self.endSession(session, reason: .disconnected, notifyPeer: false)
                }
            })
        guard let offer, active === session else {
            await endSession(session, reason: .hostStopped)
            throw DeviceLinkError.requestFailed("Could not start the Live Page video stream.")
        }
        // Immediately halt the video when a Space locks, Private Browsing starts, or the thread stops being shareable.
        session.stream.observeAccess(
            allowed: { [weak self, weak session] in
                guard let self, let session, self.active === session else { return false }
                return self.allowsAccess(session, peer: session.peer)
            },
            onRevoked: { [weak self, weak session] in
                Task { @MainActor in
                    guard let self, let session, self.active === session else { return }
                    let shareable = self.ask()?.thread(session.chatID).map(self.isShareable) == true
                    await self.endSession(session, reason: shareable ? .permissionRevoked : .spaceLocked)
                }
            })
        let size = resolved.target.contentSize
        return TakeoverOpenResponse(
            takeoverID: takeoverID, geometryGeneration: session.geometryGeneration,
            contentWidth: Int(size.width.rounded()), contentHeight: Int(size.height.rounded()),
            siteHost: resolved.target.siteHost, title: resolved.target.title,
            hostName: await bridge.identity().name, isWaitingApproval: resolved.isWaitingApproval,
            signInNeed: resolved.signInNeed, targetKind: resolved.target.kind, media: offer)
    }

    private func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse {
        guard let session = ownedSession(request.takeoverID, peer: peer) else {
            return TakeoverUpdateResponse(accepted: false, geometryGeneration: 0)
        }
        let denied = TakeoverUpdateResponse(accepted: false, geometryGeneration: session.geometryGeneration)
        guard await authorize(session, peer: peer) else { return denied }
        session.lastHeartbeat = .now
        if let width = request.viewportWidth {
            session.capture.updateViewport(width: CGFloat(width), height: request.viewportHeight.map(CGFloat.init))
        }
        session.checkSize()
        if request.requestKeyFrame { session.capture.requestKeyFrame() }
        // A device has no pointer to move, so hovering over it neither asks for permission nor for new pictures.
        let events =
            session.target.kind == .device ? request.events.filter { $0.kind != .pointerMove } : request.events
        if !events.isEmpty {
            return await session.stream.withSerializedInput {
                guard active === session, await authorize(session, peer: peer) else { return denied }
                let rejection = await session.input.apply(events, to: session.target.inputTarget) {
                    await self.checkDevice(of: session)
                    guard await self.authorize(session, peer: peer) else { return false }
                    session.checkSize()
                    return session.gate.authorizeInput(
                        sameTarget: true, sameGeneration: request.geometryGeneration == session.geometryGeneration)
                }
                if let rejection {
                    let isStale = request.geometryGeneration != session.geometryGeneration
                    return .rejected(
                        isStale ? .staleGeometry : rejection, geometryGeneration: session.geometryGeneration)
                }
                if events.contains(where: OhmTakeoverInput.canMoveFocus) { session.stream.focus?.inputMovedFocus() }
                session.capture.nudge()
                guard await authorize(session, peer: peer) else { return denied }
                return session.accepted()
            }
        }
        return session.accepted()
    }

    private func authorize(_ session: ActiveSession, peer: PeerContext) async -> Bool {
        guard await isSessionCurrent(for: peer), allowsAccess(session, peer: peer) else {
            await endSession(session, reason: .permissionRevoked, notifyPeer: false)
            return false
        }
        return true
    }

    private func allowsAccess(_ session: ActiveSession, peer: PeerContext) -> Bool {
        guard server != nil, session.capture.isActive, session.gate.active, session.gate.ownsLease else { return false }
        return Self.permitsAccess(
            sameSession: active === session && session.peer.peerID == peer.peerID,
            permitted: permitted(peer), shareable: ask()?.thread(session.chatID).map(isShareable) == true,
            owned: isTargetStillValid(session))
    }

    private func permitted(_ peer: PeerContext) -> Bool {
        guard !application.browser.isPrivateBrowsing, peer.allowsRemoteTakeover, peer.effectiveScope >= .approve,
            let livePeer = bridge.device(fingerprint: peer.publicKeyFingerprint)
        else { return false }
        return livePeer.grantedScope >= .approve && livePeer.allowsRemoteTakeover
    }

    private func submitCode(
        _ request: TakeoverSubmitCodeRequest, peer: PeerContext
    ) async -> TakeoverSubmitCodeResponse {
        func fail(_ message: String) -> TakeoverSubmitCodeResponse {
            TakeoverSubmitCodeResponse(accepted: false, errorMessage: message)
        }
        guard let server else { return fail("Host unavailable.") }
        guard let store = ask(), let thread = store.thread(request.chatID), thread.hostDeviceID == nil,
            isShareable(thread), let turn = thread.turns.last,
            let approval = turn.pendingApprovals.first(where: { $0.id == request.approvalID && $0.asksToSignIn })
        else { return fail("That sign-in request is no longer active.") }
        var gate = await openGate(
            for: peer, on: server, isPrivate: application.browser.isPrivateBrowsing,
            isLocked: !isShareable(thread), owned: true)
        guard gate != nil,
            let resolved = resolveTarget(
                .approval(chatID: thread.id, approvalID: approval.id), in: thread, store: store),
            case .tab(_, _, let page) = resolved.target.source
        else { return fail("Could not reach that sign-in page.") }
        let initialDocument = page.committedNavigationCount
        let initialURL = page.live.documentURL
        @MainActor func canSubmitCode(requireSameDocument: Bool) async -> Bool {
            guard self.server != nil, await isSessionCurrent(for: peer), permitted(peer),
                let liveStore = ask(), let liveThread = liveStore.thread(thread.id),
                liveThread.hostDeviceID == nil, isShareable(liveThread),
                let liveTurn = liveThread.turns.last, liveTurn.id == turn.id,
                liveTurn.pendingApprovals.contains(where: { $0.id == approval.id && $0.asksToSignIn }),
                let liveResolved = resolveTarget(
                    .approval(chatID: liveThread.id, approvalID: approval.id), in: liveThread, store: liveStore),
                case .tab(_, _, let livePage) = liveResolved.target.source, livePage === page
            else { return false }
            if requireSameDocument {
                guard livePage.committedNavigationCount == initialDocument,
                    livePage.live.documentURL?.scheme == initialURL?.scheme,
                    livePage.live.documentURL?.host() == initialURL?.host(),
                    livePage.live.documentURL?.port == initialURL?.port
                else { return false }
            }
            return true
        }
        guard
            await OhmTakeoverInput().submitCode(
                request.code, into: page,
                authorized: { await canSubmitCode(requireSameDocument: true) },
                canSubmitAfterEntry: { await canSubmitCode(requireSameDocument: false) })
        else {
            if await !canSubmitCode(requireSameDocument: false) {
                return fail("That sign-in request is no longer active.")
            }
            return fail("Could not find a code field on the page. Open Page to enter it directly.")
        }
        // Resolve only this waiting turn with a secret-free receipt; never log or store the code.
        if await canSubmitCode(requireSameDocument: false),
            gate!.complete(personDone: true, sameTurn: store.thread(thread.id)?.turns.last?.id == turn.id)
        {
            resumeApproval(
                approval.id, in: thread.id,
                summary: String(localized: "Entered verification code from \(peer.peerName)"),
                detail: resolved.target.siteHost, store: store)
        }
        return TakeoverSubmitCodeResponse(accepted: true)
    }

    /// A sign-in or human check that arrived after opening Live Page must name this tab. An expired binding cannot be replaced.
    static func signInApprovalID(in pending: [BrowserAskApproval], boundID: UUID?, tabID: UUID) -> UUID? {
        pending.first { approval in
            guard approval.waitsForPerson else { return false }
            if let boundID {
                return approval.id == boundID && (approval.tabID == nil || approval.tabID == tabID)
            }
            return approval.tabID == tabID
        }?.id
    }

    private func stop(_ request: TakeoverStopRequest, peer: PeerContext) async -> Bool {
        guard let session = ownedSession(request.takeoverID, peer: peer) else { return false }
        let store = ask()
        let liveThread = store?.thread(session.chatID)
        let sameTurn = session.turnID != nil && session.turnID == liveThread?.turns.last?.id
        let shouldResume = session.gate.complete(personDone: request.personDone, sameTurn: sameTurn)
        await endSession(session, reason: request.personDone ? .userDone : .userClosed, notifyPeer: false)
        if shouldResume, case .tab(let tabID, _, _) = session.target.source,
            session.approvalID == nil || session.isWaitingApproval,
            let store, let thread = store.thread(session.chatID), thread.turns.last?.id == session.turnID,
            isShareable(thread), isTargetStillValid(session),
            let approvalID = Self.signInApprovalID(
                in: thread.turns.last?.pendingApprovals ?? [], boundID: session.approvalID, tabID: tabID)
        {
            resumeApproval(
                approvalID, in: session.chatID,
                summary: String(localized: "Completed handoff on \(session.peer.peerName)"),
                detail: session.target.currentSiteHost, store: store)
        }
        return true
    }

    /// Terminates any active session owned by `(fingerprint, sessionID)` immediately without auto-resuming agents.
    func handleSessionEnded(fingerprint: String, sessionID: UUID, peerID: UUID) async {
        OhmPagePreviewCoordinator.shared.clearPeer(fingerprint: fingerprint, sessionID: sessionID)
        guard let session = active,
            session.peer.publicKeyFingerprint == fingerprint
                && session.peer.sessionID == sessionID && session.peer.peerID == peerID
        else { return }
        session.gate.disconnect()
        await endSession(session, reason: .disconnected, notifyPeer: false)
    }

    func stopAll(reason: TakeoverEndReason = .hostStopped) async {
        OhmPagePreviewCoordinator.shared.clearAllRemote()
        guard let active else { return }
        active.gate.revoke()
        await endSession(active, reason: reason, notifyPeer: reason != .disconnected)
    }

    // MARK: - Actions - Watchdog & Teardown

    private func startWatchdog(for session: ActiveSession) {
        session.watchdogTask?.cancel()
        session.watchdogTask = Task { [weak self, weak session] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, let session, self.active === session else { return }
                await self.checkDevice(of: session)
                guard self.active === session else { return }
                let reason: TakeoverEndReason?
                if ContinuousClock.now - session.lastHeartbeat >= TakeoverWire.leaseTimeout {
                    session.gate.disconnect()
                    reason = .timedOut
                } else if !self.isTargetStillValid(session) {
                    reason = .targetClosed
                } else if !self.permitted(session.peer) {
                    reason = .permissionRevoked
                } else if let thread = self.ask()?.thread(session.chatID), !self.isShareable(thread) {
                    reason = .spaceLocked
                } else {
                    reason = nil
                }
                if let reason { return await self.endSession(session, reason: reason, notifyPeer: true) }
            }
        }
    }

    private func endSession(_ session: ActiveSession, reason: TakeoverEndReason, notifyPeer: Bool = true) async {
        guard active === session else { return }
        active = nil
        sessions.finish(session.takeoverID)
        if case .tab(_, _, let page) = session.target.source { page.isWatchedRemotely = false }
        session.watchdogTask?.cancel()
        session.watchdogTask = nil
        session.stream.close()
        if case .device = session.target.source {
            // An action under way can take seconds, and neither the viewer nor a new session waits for it.
            Task {
                await session.input.finishDeviceActions()
                await releaseDevice(of: session.target)
            }
        }
        if notifyPeer,
            let wire = try? TakeoverWire.encodeEnded(TakeoverEndedEvent(takeoverID: session.takeoverID, reason: reason))
        {
            // The watchdog and the capture end sessions too, and both were just canceled. The link sends nothing for a
            // canceled task, so this goes out in one of its own.
            await Task { _ = await unicast(wire, to: session, requiresTakeover: false) }.value
        }
    }

    private func unicast(_ wire: LinkStreamEvent, to session: ActiveSession, requiresTakeover: Bool) async -> Bool {
        guard let server else { return false }
        return await server.emitUnicastEvent(
            wire, toPeerFingerprint: session.peer.publicKeyFingerprint, sessionID: session.peer.sessionID,
            requiredScope: .approve, requiresRemoteTakeover: requiresTakeover)
    }

    private func resumeApproval(
        _ approvalID: UUID, in chatID: UUID, summary: String, detail: String, store: AskSessionStore
    ) {
        store.recordTakeoverReceipt(in: chatID, summary: summary, detail: detail.isEmpty ? nil : detail)
        store.answer(approvalID, allowed: true)
    }

    private func showHostNotice(for session: ActiveSession) {
        let message =
            if case .device(let device) = session.target.source {
                String(localized: "\(session.peer.peerName) is using \(device.name)")
            } else {
                String(localized: "\(session.peer.peerName) is using this page")
            }
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: message,
                systemImage: "rectangle.inset.filled.and.person.filled",
                action: BrowserNoticeAction(title: String(localized: "Stop")) { [weak self, weak session] in
                    Task { @MainActor in
                        if let session { await self?.endSession(session, reason: .hostStopped) }
                    }
                }))
    }

    // MARK: - Actions - Simulators

    /// Who Ohm's device tools hold a simulator for when the chat uses it. The hold lasts from one tool call to the next.
    private static func deviceOwner(_ threadID: UUID) -> String { "thread:\(threadID.uuidString)" }

    private static func devices(of threadID: UUID) async -> [OhmDeviceInfo] {
        await OhmDeviceController.shared.leasedDevices(by: deviceOwner(threadID))
    }

    /// Joins the chat's simulator as a viewer, so it stays up while someone watches. Any other target needs no hold.
    private func holdDevice(of target: ResolvedTarget, for threadID: UUID) async -> Bool {
        guard case .device(let device) = target.source else { return true }
        // Attaching to a device the chat let go of meanwhile would start it again, for nobody.
        guard await Self.devices(of: threadID).contains(where: { $0.id == device.id }),
            (try? await OhmDeviceController.shared.openOrAttach(id: device.id, owner: device.viewer, asViewer: true))
                != nil
        else { return false }
        return await Self.devices(of: threadID).contains { $0.id == device.id }
    }

    private func releaseDevice(of target: ResolvedTarget) async {
        guard case .device(let device) = target.source else { return }
        await OhmDeviceController.shared.releaseLease(deviceID: device.id, owner: device.viewer)
    }

    private func checkDevice(of session: ActiveSession) async {
        guard case .device(let device) = session.target.source else { return }
        session.holdsDevice = await Self.devices(of: session.chatID).contains { $0.id == device.id }
    }

    // MARK: - Actions - Target Resolution

    private func resolveTarget(
        _ ref: TakeoverTargetRef, in thread: BrowserAskThread, store: AskSessionStore, devices: [OhmDeviceInfo] = []
    ) -> (target: ResolvedTarget, approvalID: UUID?, isWaitingApproval: Bool, signInNeed: SignInNeed?)? {
        func appTarget(_ app: OhmUsedApp) -> ResolvedTarget? {
            app.window.map {
                ResolvedTarget(source: .app(usedApp: app, window: $0), siteHost: app.app.name, title: app.app.name)
            }
        }
        func firstTarget(tabID: UUID?, approval: UUID?, waits: Bool, need: SignInNeed?)
            -> (ResolvedTarget, UUID?, Bool, SignInNeed?)?
        {
            if let tabID, let resolved = resolveTab(tabID) { return (resolved, approval, waits, need) }
            return OhmUsedApps.shared.apps(of: thread.id).first.flatMap(appTarget).map { ($0, approval, false, nil) }
        }
        let defaultTab = thread.boundTabID ?? store.previewTabIDs[thread.id]?.first
        func matchingSignInApproval(for tabID: UUID?) -> BrowserAskApproval? {
            guard let tabID else { return nil }
            return thread.turns.last?.pendingApprovals.first { $0.waitsForPerson && $0.tabID == tabID }
        }
        switch ref {
        case .approval(_, let approvalID):
            guard let approval = thread.turns.last?.pendingApprovals.first(where: { $0.id == approvalID }) else {
                return nil
            }
            return firstTarget(
                tabID: approval.tabID ?? defaultTab, approval: approval.id,
                waits: approval.waitsForPerson, need: approval.signInNeed)
        case .surface(_, let surfaceID):
            let worked = Set(store.previewTabIDs[thread.id] ?? [])
            if let resolved = resolveTab(surfaceID, ownedBy: thread.id, worked: worked) {
                let pending = matchingSignInApproval(for: surfaceID)
                return (resolved, pending?.id, pending != nil, pending?.signInNeed)
            }
            if let device = devices.first(where: { token(forDevice: $0.id) == surfaceID }) {
                let shown = OhmTakeoverDevice(device, viewer: "takeover:\(UUID().uuidString)")
                return (
                    ResolvedTarget(source: .device(shown), siteHost: device.name, title: device.name), nil, false, nil
                )
            }
            let app = OhmUsedApps.shared.apps(of: thread.id).first { tokenForApp($0) == surfaceID }
            return app.flatMap(appTarget).map { ($0, nil, false, nil) }
        case .chat:
            let pending = matchingSignInApproval(for: defaultTab)
            return firstTarget(
                tabID: defaultTab, approval: pending?.id, waits: pending != nil, need: pending?.signInNeed)
        }
    }

    private func resolveTab(_ tabID: UUID, ownedBy threadID: UUID? = nil, worked: Set<UUID> = []) -> ResolvedTarget? {
        for space in unlockedShareableSpaces() {
            guard
                let tab = space.tabs.models.first(where: {
                    $0.id == tabID && OhmOhmBrowserBridge.showsWebPage($0)
                        && (threadID == nil || $0.agentID == threadID || worked.contains($0.id))
                })
            else { continue }
            guard let page = application.pages.agentPage(for: tab, in: space) else { return nil }
            return ResolvedTarget(
                source: .tab(tabID: tab.id, spaceID: space.id, page: page),
                siteHost: tab.url.flatMap(URL.init(string:))?.host() ?? "", title: tab.displayTitle)
        }
        return nil
    }

    private func isTargetStillValid(_ session: ActiveSession) -> Bool {
        guard let store = ask(), let thread = store.thread(session.chatID), thread.hostDeviceID == nil else {
            return false
        }
        switch session.target.source {
        case .tab(let tabID, let spaceID, let page):
            guard let space = unlockedShareableSpaces().first(where: { $0.id == spaceID }),
                let tab = space.tabs.models.first(where: { $0.id == tabID && OhmOhmBrowserBridge.showsWebPage($0) }),
                application.pages.residentPage(ofTab: tabID) === page
            else { return false }
            return tab.agentID == thread.id || thread.boundTabID == tabID
                || store.previewTabIDs[thread.id]?.contains(tabID) == true
                || thread.turns.last?.pendingApprovals.contains {
                    $0.id == session.approvalID && $0.tabID == tabID
                } == true
        case .app(let usedApp, let window):
            return usedApp.window?.id == window.id && usedApp.window?.pid == window.pid
                && OhmUsedApps.shared.apps(of: session.chatID).contains { $0 === usedApp }
        case .device: return session.holdsDevice
        }
    }

    private func shareableThread(_ chatID: UUID, for peer: PeerContext) -> (AskSessionStore, BrowserAskThread)? {
        guard permitted(peer), let store = ask(), let thread = store.thread(chatID), isShareable(thread)
        else { return nil }
        return (store, thread)
    }

    private func isSessionCurrent(for peer: PeerContext) async -> Bool {
        guard let server else { return false }
        return await server.isSessionCurrent(fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID)
    }

    private func ownedSession(_ takeoverID: UUID, peer: PeerContext) -> ActiveSession? {
        guard let session = active, session.takeoverID == takeoverID, session.peer.peerID == peer.peerID,
            session.peer.publicKeyFingerprint == peer.publicKeyFingerprint, session.peer.sessionID == peer.sessionID
        else { return nil }
        return session
    }

    private func openGate(
        for peer: PeerContext, on server: DeviceLinkHostServer, isPrivate: Bool, isLocked: Bool, owned: Bool
    ) async -> LinkedTakeoverGate? {
        let status = await livePeerStatus(
            fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID, on: server)
        var gate = LinkedTakeoverGate()
        return gate.open(
            linked: status.linked, permitted: status.permitted, currentSession: status.current,
            isPrivate: isPrivate, isLocked: isLocked, surfaceOwnedByThread: owned) ? gate : nil
    }

    private func livePeerStatus(
        fingerprint: String, sessionID: UUID, on server: DeviceLinkHostServer
    ) async -> (linked: Bool, permitted: Bool, current: Bool) {
        let current = await server.isSessionCurrent(fingerprint: fingerprint, sessionID: sessionID)
        let livePeer = bridge.device(fingerprint: fingerprint)
        let permitted = (livePeer?.grantedScope ?? .tabsOnly) >= .approve && livePeer?.allowsRemoteTakeover == true
        return (livePeer != nil, permitted, current)
    }

    private func endActiveIf(_ matches: (ResolvedTarget) -> Bool) {
        if let active, matches(active.target) { Task { await self.endSession(active, reason: .targetClosed) } }
    }

    private func isShareable(_ thread: BrowserAskThread) -> Bool {
        OhmMacDeviceLinkHost.isShareableThread(
            thread, in: application.browser.core, spaceAccess: application.spaceAccess)
    }

    private func unlockedShareableSpaces() -> [SpaceModel] {
        OhmLiveStream.unlockedShareableSpaces(in: application.browser.core, spaceAccess: application.spaceAccess)
    }

    private func tokenForApp(_ app: OhmUsedApp) -> UUID { token(for: app.id) }
    private func token(forDevice id: String) -> UUID { token(for: "device:\(id)") }

    private func token(for key: String) -> UUID {
        if let existing = surfaceTokens[key] { return existing }
        let created = UUID()
        surfaceTokens[key] = created
        return created
    }
}

extension OhmSimulatedPlatform {
    fileprivate var systemName: String {
        switch self {
        case .ios, .iosPhysical: "iOS"
        case .android: "Android"
        case .watchOS: "watchOS"
        case .tvOS: "tvOS"
        case .visionOS: "visionOS"
        }
    }
}
