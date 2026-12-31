import AppKit
import Foundation
import OSLog
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Synchronization

/// One live stream and the input that comes back for it, as both `OhmTakeoverHost` and `OhmScreenShareHost` run it.
/// Owns input serialization, focus tracking, geometry updates, response building, and immediate access-loss halt.
@MainActor
class OhmLiveStream {
    // MARK: - Variables

    let id: UUID
    let input = OhmTakeoverInput()
    let target: OhmTakeoverInput.Target
    let capture: OhmTakeoverCapture
    private(set) var generation: Int
    private(set) var size = CGSize.zero
    private(set) var lastHeartbeat = ContinuousClock.Instant.now
    /// What to call the site of something that isn't a page.
    private let siteHost: String?
    private var focus: OhmTakeoverFocus?
    private var isApplying = false
    private var applyWaiters: [CheckedContinuation<Void, Never>] = []
    private var revocationTask: Task<Void, Never>?
    private var isClosed = false

    private var contentSize: CGSize {
        switch target {
        case .display(let display): return CGDisplayBounds(display).size
        case .appWindow(let window):
            let size = window.boundsNow.size
            return size.width >= 100 && size.height >= 100 ? size : CGSize(width: 1024, height: 700)
        case .device(let device): return device.size(isWide: capture.deviceIsWide)
        case .browserPage(let page): return OhmTakeoverCapture.viewport(of: page)
        }
    }

    /// The page it shows, when it shows one. A sign-in often moves on from the address it opened with.
    private var page: BrowserPage? { if case .browserPage(let page) = target { page } else { nil } }
    var currentSiteHost: String? { page?.live.documentURL?.host() ?? siteHost }

    // MARK: - Initializers

    init(
        id: UUID, generation: Int = 1, target: OhmTakeoverInput.Target, capture: OhmTakeoverCapture,
        siteHost: String? = nil
    ) {
        (self.id, self.generation, self.target, self.capture) = (id, generation, target, capture)
        self.siteHost = siteHost
        size = contentSize
        capture.mediaState.setGeneration(generation)
        guard let page else { return }
        let focus = OhmTakeoverFocus(
            document: { page.committedNavigationCount },
            look: { [input] in await input.focusedField(on: .browserPage(page)) })
        // The viewer opens its keyboard for a field, so the news doesn't wait for the page to look different.
        focus.onChange = { [weak self, weak capture] in
            guard let self, let capture else { return }
            capture.mediaState.setFocused(self.focus?.current != nil)
            capture.requestKeyFrame()
        }
        self.focus = focus
    }

    // MARK: - Actions - Updates

    static func unlockedShareableSpaces(
        in core: OhmKernel, spaceAccess: BrowserSpaceAccessController
    ) -> [SpaceModel] {
        core.state.workspaces.values
            .filter { $0.kind.keepsAppPreferences && !$0.kind.isPrivate }
            .flatMap(\.spaces.models)
            .filter { !spaceAccess.isLocked($0) }
    }

    func checkSize() {
        guard size != contentSize else { return }
        size = contentSize
        generation += 1
        capture.mediaState.setGeneration(generation)
        capture.requestKeyFrame()
    }

    /// Takes note that the viewer is there, and of the picture it asks for.
    func heard(_ request: TakeoverUpdateRequest) {
        lastHeartbeat = .now
        if let width = request.viewportWidth {
            capture.updateViewport(width: CGFloat(width), height: request.viewportHeight.map(CGFloat.init))
        }
        if request.requestKeyFrame { capture.requestKeyFrame() }
    }

    /// What an update whose `events` were acted on answers, without asking the page anything.
    func accepted(_ events: [TakeoverInputEvent] = []) -> TakeoverUpdateResponse {
        if events.contains(where: OhmTakeoverInput.canMoveFocus) { focus?.inputMovedFocus() }
        if !events.isEmpty { capture.nudge() }
        let field = focus?.current
        return TakeoverUpdateResponse(
            accepted: true, geometryGeneration: generation, textInputFocused: field != nil,
            textInputPoint: field?.point, textInputRect: field?.rect, textInputKind: field?.kind,
            textInputHasUsername: field?.hasUsername, textInputHasPassword: field?.hasPassword,
            textInputBlocked: input.isSecureInputBlocked(on: target) ? true : nil, siteHost: currentSiteHost,
            siteOrigin: page?.live.documentURL.flatMap(CredentialOrigin.init(url:))?.description,
            supportsCredentialFill: page == nil ? nil : true)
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

    // MARK: - Actions - Revocation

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
                    self.capture.closeMedia()
                    onRevoked()
                    return
                }
                for await _ in stream { break }
            }
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        revocationTask?.cancel()
        revocationTask = nil
        capture.closeMedia()
        focus?.stop()
        input.releaseHeldInputs(on: target)
        capture.stop()
        for waiter in applyWaiters { waiter.resume() }
        applyWaiters.removeAll()
    }
}

/// Host-side coordinator for remote Live Page takeover and per-thread remote agent surfaces.
/// Enforces `LinkedTakeoverGate` on every open, input batch, disconnect, lock, and completion,
/// and streams video strictly over a media session of its own.
@MainActor
final class OhmTakeoverHost: TakeoverHosting {
    // MARK: - Actions - Authorization

    // gdp: law Replaced sessions cannot act: result implies sameSession
    // gdp: law Locked or revoked targets cannot act: result implies (permitted && shareable && owned)
    static func permitsAccess(sameSession: Bool, permitted: Bool, shareable: Bool, owned: Bool) -> Bool {
        return sameSession && permitted && shareable && owned
    }

    // MARK: - Types

    private struct ResolvedTarget {
        enum Source {
            case tab(tabID: UUID, spaceID: UUID, page: BrowserPage)
            case app(usedApp: OhmUsedApp, window: OhmMacComputerWindow)
            case device(OhmTakeoverDevice)
        }

        let source: Source
        let siteHost: String
        let title: String

        /// What it is to the viewer, to the capture and to the input.
        var parts: (kind: RemoteAgentSurface.Kind, capture: OhmTakeoverCapture.Source, input: OhmTakeoverInput.Target) {
            switch source {
            case .tab(_, _, let page): (.tab, .browserPage(page), .browserPage(page))
            case .app(let usedApp, let window): (.app, .appWindow(usedApp, window), .appWindow(window))
            case .device(let device): (.device, .device(device), .device(device))
            }
        }
    }

    /// Something a chat works in, as its viewers may see it.
    @MainActor
    private enum Surface {
        case device(OhmDeviceInfo)
        case tab(TabStateModel, SpaceModel)
        case app(OhmUsedApp, OhmMacComputerWindow)

        var url: String? { if case .tab(let tab, _) = self { tab.url } else { nil } }
    }

    /// The page a tab showed and the Space it was in. A tab keeps its ID as it moves to another Space.
    private struct TabPlace: Equatable {
        let spaceID: UUID
        let pageID: UUID?
    }

    private struct ChatSurfaces {
        let store: AskSessionStore
        let thread: BrowserAskThread
        let items: [(id: UUID, surface: Surface)]

        subscript(id: UUID) -> Surface? { items.first { $0.id == id }?.surface }
    }

    private final class ActiveSession: OhmLiveStream {
        let chatID: UUID
        let turnID: UUID?
        let approvalID: UUID?
        let isWaitingApproval: Bool
        let peer: PeerContext
        var gate: LinkedTakeoverGate
        let shown: ResolvedTarget
        /// Whether the chat still had its simulator when last asked. Only the device controller knows.
        var holdsDevice = true
        var watchdogTask: Task<Void, Never>?

        init(
            thread: BrowserAskThread, approval: BrowserAskApproval?, peer: PeerContext, gate: LinkedTakeoverGate,
            shown: ResolvedTarget, capture: OhmTakeoverCapture
        ) {
            (chatID, turnID, approvalID) = (thread.id, thread.turns.last?.id, approval?.id)
            isWaitingApproval = shown.parts.kind == .tab && approval?.waitsForPerson == true
            (self.peer, self.gate, self.shown) = (peer, gate, shown)
            super.init(id: UUID(), target: shown.parts.input, capture: capture, siteHost: shown.siteHost)
        }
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
    var takePreview: @MainActor (OhmTakeoverCapture.Source) async -> Data? = OhmTakeoverCapture.snapshotPreview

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
        return TakeoverLinkCapability(host: self)
    }

    // MARK: - Actions - Remote Agent Surfaces

    /// What chat `chatID` works in now, or nil when `peer` may not see it. Its simulators come first, since it keeps
    /// one for as long as it works in it, and the tabs beside it are often only looked up.
    private func surfaces(of chatID: UUID, for peer: PeerContext, withDevices: Bool = true) async -> ChatSurfaces? {
        let devices = withDevices ? await Self.devices(of: chatID) : []
        guard await isSessionCurrent(for: peer), permitted(peer), let store = ask(), let thread = store.thread(chatID),
            isShareable(thread)
        else { return nil }
        let worked = Set(store.previewTabIDs[thread.id] ?? [])
        var items = devices.map { (id: token(forDevice: $0.id), surface: Surface.device($0)) }
        for space in unlockedShareableSpaces() {
            for tab in space.tabs.models
            where OhmOhmBrowserBridge.showsWebPage(tab) && (tab.agentID == thread.id || worked.contains(tab.id)) {
                items.append((tab.id, .tab(tab, space)))
            }
        }
        // One that failed to launch, or closed its windows, has nothing to open.
        items += OhmUsedApps.shared.apps(of: thread.id).compactMap { app in
            app.window.map { (token(for: app.id), .app(app, $0)) }
        }
        return ChatSurfaces(store: store, thread: thread, items: items)
    }

    private func captureSource(of surface: Surface) -> OhmTakeoverCapture.Source? {
        switch surface {
        case .device(let device): .device(OhmTakeoverDevice(device, viewer: ""))
        case .tab(let tab, let space): residentPage(of: tab, in: space).map { .browserPage($0) }
        case .app(let app, let window): .appWindow(app, window)
        }
    }

    private func residentPage(of tab: TabStateModel, in space: SpaceModel) -> BrowserPage? {
        application.pages.residentPage(matching: .init(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
    }

    private func place(of surface: Surface) -> TabPlace? {
        guard case .tab(let tab, let space) = surface else { return nil }
        return TabPlace(spaceID: space.id, pageID: residentPage(of: tab, in: space)?.enginePage.id)
    }

    /// Whether a picture taken of surface `id` at `place` still is one of what `chat` has there now.
    private func isStill(_ id: UUID, at place: TabPlace?, in chat: ChatSurfaces?) -> Bool {
        chat?[id].map { self.place(of: $0) == place } == true
    }

    func listSurfaces(_ request: RemoteAgentSurfacesRequest, peer: PeerContext) async -> RemoteAgentSurfacesResponse {
        let withDevices = request.acceptsDevices == true
        guard var now = await surfaces(of: request.chatID, for: peer, withDevices: withDevices) else {
            return .init(surfaces: [])
        }
        var previews: [UUID: (place: TabPlace?, url: String?, jpeg: Data)] = [:]
        for (id, surface) in request.includePreviews ? now.items : [] {
            guard now[id] != nil, let source = captureSource(of: surface) else { continue }
            let (place, url) = (self.place(of: surface), surface.url)
            let jpeg = await takePreview(source)
            // The peer's access, Space locks, Private Browsing and what the chat owns are all looked at again after each
            // capture. A picture goes along only while its surface shows the same page at the same address in the same Space.
            guard let next = await surfaces(of: request.chatID, for: peer, withDevices: withDevices) else {
                return .init(surfaces: [])
            }
            now = next
            if let jpeg, isStill(id, at: place, in: now) { previews[id] = (place, url, jpeg) }
        }
        return .init(
            surfaces: now.items.map { id, surface in
                let preview = previews[id].flatMap {
                    $0.url == surface.url && isStill(id, at: $0.place, in: now) ? $0.jpeg : nil
                }
                return describe(surface, as: id, in: now, preview: preview)
            })
    }

    private func describe(
        _ surface: Surface, as id: UUID, in chat: ChatSurfaces, preview: Data?
    ) -> RemoteAgentSurface {
        switch surface {
        case .device(let device):
            return RemoteAgentSurface(
                id: id, kind: .device, title: device.name,
                siteHost: [device.platform.systemName, device.osVersion].compactMap(\.self).joined(separator: " "),
                bundleID: device.platform.rawValue, isWorking: chat.thread.isRunning, previewJPEG: preview)
        case .app(let app, _):
            return RemoteAgentSurface(
                id: id, kind: .app, title: app.app.name, bundleID: app.app.bundleID,
                isWorking: app.phase == .working, previewJPEG: preview)
        case .tab(let tab, _):
            let rawURL = tab.url.flatMap(URL.init(string:))
            let copiedURL = rawURL.flatMap { application.browser.core.linkToCopy($0, title: tab.displayTitle).url }
            let host = (copiedURL?.host() ?? rawURL?.host())?.nilIfEmpty
            return RemoteAgentSurface(
                id: id, kind: .tab, title: tab.displayTitle.nilIfEmpty ?? host ?? "Page", siteHost: host,
                urlString: copiedURL?.absoluteString, isWorking: chat.store.isWorking(on: tab.id, in: chat.thread),
                isAgentTab: tab.placement == .agent, previewJPEG: preview)
        }
    }

    func watchPreviews(_ request: PreviewWatchRequest, peer: PeerContext) async -> Bool {
        let chatID = request.chatID
        let now = request.entries.isEmpty ? nil : await surfaces(of: chatID, for: peer)
        OhmPagePreviewCoordinator.shared.updateRemoteChat(
            peerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID, chatID: chatID,
            entries: now == nil ? [] : request.entries
        ) { id in
            guard let surface = now?[id], let source = captureSource(of: surface) else { return nil }
            let place = self.place(of: surface)
            var pageID: UUID?
            if case .browserPage(let page) = source { pageID = page.enginePage.id }
            return (
                pageID: pageID,
                target: .init(
                    source: source,
                    validate: { [weak self] in
                        guard let self else { return false }
                        return isStill(id, at: place, in: await surfaces(of: chatID, for: peer))
                    },
                    emit: { [weak self] preview in
                        guard let self, let wire = try? TakeoverWire.encodePreview(preview) else { return false }
                        return await unicast(wire, to: peer, permission: .takeover)
                    })
            )
        }
        return request.entries.isEmpty || now != nil
    }

    func closeSurface(_ request: RemoteCloseSurfaceRequest, peer: PeerContext) async -> Bool {
        guard let now = await surfaces(of: request.chatID, for: peer), let surface = now[request.surfaceID] else {
            return false
        }
        if case .tab(let tab, _) = surface, tab.placement != .agent || tab.agentID != now.thread.id { return false }
        if let active, surfaceID(of: active.shown) == request.surfaceID {
            Task { await endSession(active, reason: .targetClosed) }
        }
        switch surface {
        case .tab(let tab, let space): application.browser.closeSessionTab(tab.id, in: space.id)
        case .app(let app, _): OhmUsedApps.shared.remove(app)
        case .device(let device):
            // It only stops being the chat's. One Ohm started shuts down later, unless the chat goes back to it.
            await OhmDeviceController.shared.releaseLease(deviceID: device.id, owner: Self.deviceOwner(now.thread.id))
        }
        return true
    }

    private func surfaceID(of target: ResolvedTarget) -> UUID {
        switch target.source {
        case .tab(let tabID, _, _): tabID
        case .app(let usedApp, _): token(for: usedApp.id)
        case .device(let device): token(forDevice: device.id)
        }
    }

    // MARK: - Actions - Takeover Lifecycle

    func open(_ request: TakeoverOpenRequest, peer: PeerContext) async throws -> TakeoverOpenResponse {
        guard server != nil else { throw DeviceLinkError.transportClosed }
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
            for: peer, isPrivate: application.browser.isPrivateBrowsing || isPrivateOrLocked,
            isLocked: isPrivateOrLocked, owned: resolved != nil)
        guard let gate, let (target, approval) = resolved, active === previous, isShareable(thread.id, for: peer) else {
            throw DeviceLinkError.requestFailed("This page or app window isn’t available for remote Live Page.")
        }
        let session = ActiveSession(
            thread: thread, approval: approval, peer: peer, gate: gate, shown: target,
            capture: OhmTakeoverCapture(
                source: target.parts.capture, maxWidth: CGFloat(request.viewportWidth),
                maxHeight: CGFloat(request.viewportHeight), audience: .personSigningIn))
        if let previous { await endSession(previous, reason: .sessionReplaced) }
        guard await holdDevice(of: target, for: thread.id), await isSessionCurrent(for: peer), active == nil,
            isShareable(thread.id, for: peer), session.capture.isActive, isTargetStillValid(session)
        else {
            session.close()
            await releaseDevice(of: target)
            throw DeviceLinkError.transportClosed
        }
        if case .tab(_, _, let page) = target.source { page.isWatchedRemotely = true }
        active = session
        sessions.begin(session.id) { [weak self, weak session] in
            Task { @MainActor in if let session { await self?.endSession(session, reason: .sessionReplaced) } }
        }
        if case .app = target.source { session.input.watchLocalInput() }

        showHostNotice(for: session)
        startWatchdog(for: session)
        session.capture.onFailure = { [weak self, weak session] in
            Task { @MainActor in if let session { await self?.endSession(session, reason: .hostStopped) } }
        }
        let offer = await session.capture.startMedia(
            for: peer, purpose: .livePage, requestedMaxFPS: request.maxFPS,
            onClosed: { [weak self, weak session] in
                Task { @MainActor in
                    if let session { await self?.endSession(session, reason: .disconnected, notifyPeer: false) }
                }
            })
        guard let offer, active === session else {
            await endSession(session, reason: .hostStopped)
            throw DeviceLinkError.requestFailed("Could not start the Live Page video stream.")
        }
        // Immediately halt the video when a Space locks, Private Browsing starts, or the thread stops being shareable.
        session.observeAccess(
            allowed: { [weak self, weak session] in
                guard let self, let session, self.active === session else { return false }
                return self.allowsAccess(session, peer: session.peer)
            },
            onRevoked: { [weak self, weak session] in
                Task { @MainActor in
                    guard let self, let session else { return }
                    let shareable = self.ask()?.thread(session.chatID).map(self.isShareable) == true
                    await self.endSession(session, reason: shareable ? .permissionRevoked : .spaceLocked)
                }
            })
        return TakeoverOpenResponse(
            takeoverID: session.id, geometryGeneration: session.generation,
            contentWidth: Int(session.size.width.rounded()), contentHeight: Int(session.size.height.rounded()),
            siteHost: target.siteHost, title: target.title, hostName: await bridge.identity().name,
            isWaitingApproval: session.isWaitingApproval, targetKind: target.parts.kind, media: offer)
    }

    func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse {
        guard let session = ownedSession(request.takeoverID, peer: peer) else {
            return TakeoverUpdateResponse(accepted: false, geometryGeneration: 0)
        }
        let denied = TakeoverUpdateResponse(accepted: false, geometryGeneration: session.generation)
        guard await authorize(session, peer: peer) else { return denied }
        session.heard(request)
        session.checkSize()
        // A device has no pointer to move, so hovering over it neither asks for permission nor for new pictures.
        let events =
            session.shown.parts.kind == .device ? request.events.filter { $0.kind != .pointerMove } : request.events
        guard !events.isEmpty else { return session.accepted() }
        return await session.withSerializedInput {
            guard active === session, await authorize(session, peer: peer) else { return denied }
            let rejection = await session.input.apply(events, to: session.target) {
                await self.checkDevice(of: session)
                guard await self.authorize(session, peer: peer) else { return false }
                session.checkSize()
                return session.gate.authorizeInput(
                    sameTarget: true, sameGeneration: request.geometryGeneration == session.generation)
            }
            if let rejection {
                let isStale = request.geometryGeneration != session.generation
                return .rejected(isStale ? .staleGeometry : rejection, geometryGeneration: session.generation)
            }
            guard await authorize(session, peer: peer) else { return denied }
            return session.accepted(events)
        }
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

    func submitCode(
        _ request: TakeoverSubmitCodeRequest, peer: PeerContext
    ) async -> TakeoverSubmitCodeResponse {
        func fail(_ message: String) -> TakeoverSubmitCodeResponse {
            TakeoverSubmitCodeResponse(accepted: false, errorMessage: message)
        }
        guard server != nil else { return fail("Host unavailable.") }
        guard let store = ask(), let thread = store.thread(request.chatID), thread.hostDeviceID == nil,
            isShareable(thread), let turn = thread.turns.last,
            let approval = turn.pendingApprovals.first(where: { $0.id == request.approvalID && $0.asksToSignIn })
        else { return fail("That sign-in request is no longer active.") }
        var gate = await openGate(
            for: peer, isPrivate: application.browser.isPrivateBrowsing,
            isLocked: !isShareable(thread), owned: true)
        guard gate != nil,
            let (target, _) = resolveTarget(
                .approval(chatID: thread.id, approvalID: approval.id), in: thread, store: store),
            case .tab(_, _, let page) = target.source
        else { return fail("Could not reach that sign-in page.") }
        let initialDocument = page.committedNavigationCount
        let initialURL = page.live.documentURL
        @MainActor func canSubmitCode(requireSameDocument: Bool) async -> Bool {
            guard self.server != nil, await isSessionCurrent(for: peer), permitted(peer),
                let liveStore = ask(), let liveThread = liveStore.thread(thread.id),
                liveThread.hostDeviceID == nil, isShareable(liveThread),
                let liveTurn = liveThread.turns.last, liveTurn.id == turn.id,
                liveTurn.pendingApprovals.contains(where: { $0.id == approval.id && $0.asksToSignIn }),
                let (liveTarget, _) = resolveTarget(
                    .approval(chatID: liveThread.id, approvalID: approval.id), in: liveThread, store: liveStore),
                case .tab(_, _, let livePage) = liveTarget.source, livePage === page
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
                detail: target.siteHost, store: store)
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

    func stop(_ request: TakeoverStopRequest, peer: PeerContext) async -> Bool {
        guard let session = ownedSession(request.takeoverID, peer: peer) else { return false }
        let store = ask()
        let liveThread = store?.thread(session.chatID)
        let sameTurn = session.turnID != nil && session.turnID == liveThread?.turns.last?.id
        let shouldResume = session.gate.complete(personDone: request.personDone, sameTurn: sameTurn)
        await endSession(session, reason: request.personDone ? .userDone : .userClosed, notifyPeer: false)
        if shouldResume, case .tab(let tabID, _, _) = session.shown.source,
            session.approvalID == nil || session.isWaitingApproval,
            let store, let thread = store.thread(session.chatID), thread.turns.last?.id == session.turnID,
            isShareable(thread), isTargetStillValid(session),
            let approvalID = Self.signInApprovalID(
                in: thread.turns.last?.pendingApprovals ?? [], boundID: session.approvalID, tabID: tabID)
        {
            resumeApproval(
                approvalID, in: session.chatID,
                summary: String(localized: "Completed handoff on \(session.peer.peerName)"),
                detail: session.currentSiteHost ?? "", store: store)
        }
        return true
    }

    /// Terminates any active session owned by `(fingerprint, sessionID)` immediately without auto-resuming agents.
    func handleSessionEnded(fingerprint: String, sessionID: UUID, peerID: UUID) async {
        OhmPagePreviewCoordinator.shared.clearPeer(fingerprint: fingerprint, sessionID: sessionID)
        guard let session = active, session.peer.publicKeyFingerprint == fingerprint,
            session.peer.sessionID == sessionID, session.peer.peerID == peerID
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
        sessions.finish(session.id)
        if case .tab(_, _, let page) = session.shown.source { page.isWatchedRemotely = false }
        session.watchdogTask?.cancel()
        session.close()
        if case .device = session.shown.source {
            // An action under way can take seconds, and neither the viewer nor a new session waits for it.
            Task {
                await session.input.finishDeviceActions()
                await releaseDevice(of: session.shown)
            }
        }
        if notifyPeer, let wire = try? TakeoverWire.encodeEnded(.init(takeoverID: session.id, reason: reason)) {
            // The watchdog and the capture end sessions too, and both were just canceled. The link sends nothing for a
            // canceled task, so this goes out in one of its own.
            await Task { _ = await unicast(wire, to: session.peer, permission: .scopeOnly) }.value
        }
    }

    private func unicast(
        _ wire: LinkStreamEvent, to peer: PeerContext, permission: DeviceLinkHostServer.UnicastPermission
    ) async -> Bool {
        await server?.emitUnicastEvent(
            wire, toPeerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID, permission: permission)
            == true
    }

    private func resumeApproval(
        _ approvalID: UUID, in chatID: UUID, summary: String, detail: String, store: AskSessionStore
    ) {
        store.recordTakeoverReceipt(in: chatID, summary: summary, detail: detail.isEmpty ? nil : detail)
        store.answer(approvalID, allowed: true)
    }

    private func showHostNotice(for session: ActiveSession) {
        let message =
            if case .device(let device) = session.shown.source {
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
        guard case .device(let device) = session.shown.source else { return }
        session.holdsDevice = await Self.devices(of: session.chatID).contains { $0.id == device.id }
    }

    // MARK: - Actions - Target Resolution

    /// What `ref` stands for, and the approval of the chat's that opening it is for.
    private func resolveTarget(
        _ ref: TakeoverTargetRef, in thread: BrowserAskThread, store: AskSessionStore, devices: [OhmDeviceInfo] = []
    ) -> (target: ResolvedTarget, approval: BrowserAskApproval?)? {
        let pending = thread.turns.last?.pendingApprovals ?? []
        let apps = OhmUsedApps.shared.apps(of: thread.id)
        func appTarget(_ app: OhmUsedApp?) -> ResolvedTarget? {
            guard let app, let window = app.window else { return nil }
            return .init(source: .app(usedApp: app, window: window), siteHost: app.app.name, title: app.app.name)
        }
        func signIn(on tabID: UUID?) -> BrowserAskApproval? {
            tabID.flatMap { id in pending.first { $0.waitsForPerson && $0.tabID == id } }
        }
        let defaultTab = thread.boundTabID ?? store.previewTabIDs[thread.id]?.first
        let (tabID, approval): (UUID?, BrowserAskApproval?)
        switch ref {
        case .approval(_, let approvalID):
            guard let named = pending.first(where: { $0.id == approvalID }) else { return nil }
            (tabID, approval) = (named.tabID ?? defaultTab, named)
        case .surface(_, let surfaceID):
            let worked = Set(store.previewTabIDs[thread.id] ?? [])
            if let target = resolveTab(surfaceID, ownedBy: thread.id, worked: worked) {
                return (target, signIn(on: surfaceID))
            }
            if let device = devices.first(where: { token(forDevice: $0.id) == surfaceID }) {
                let shown = OhmTakeoverDevice(device, viewer: "takeover:\(UUID().uuidString)")
                return (.init(source: .device(shown), siteHost: device.name, title: device.name), nil)
            }
            return appTarget(apps.first { token(for: $0.id) == surfaceID }).map { ($0, nil) }
        case .chat: (tabID, approval) = (defaultTab, signIn(on: defaultTab))
        }
        return (tabID.flatMap { resolveTab($0) } ?? appTarget(apps.first)).map { ($0, approval) }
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
        switch session.shown.source {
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

    private func isShareable(_ chatID: UUID, for peer: PeerContext) -> Bool {
        permitted(peer) && ask()?.thread(chatID).map(isShareable) == true
    }

    private func isSessionCurrent(for peer: PeerContext) async -> Bool {
        guard let server else { return false }
        return await server.isSessionCurrent(fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID)
    }

    private func ownedSession(_ takeoverID: UUID, peer: PeerContext) -> ActiveSession? {
        active.flatMap { $0.id == takeoverID && $0.peer.isSameSession(as: peer) ? $0 : nil }
    }

    private func openGate(
        for peer: PeerContext, isPrivate: Bool, isLocked: Bool, owned: Bool
    ) async -> LinkedTakeoverGate? {
        let isCurrent = await isSessionCurrent(for: peer)
        let device = bridge.device(fingerprint: peer.publicKeyFingerprint)
        var gate = LinkedTakeoverGate()
        return gate.open(
            linked: device != nil,
            permitted: (device?.grantedScope ?? .tabsOnly) >= .approve && device?.allowsRemoteTakeover == true,
            currentSession: isCurrent, isPrivate: isPrivate, isLocked: isLocked, surfaceOwnedByThread: owned)
            ? gate : nil
    }

    private func isShareable(_ thread: BrowserAskThread) -> Bool {
        OhmMacDeviceLinkHost.isShareableThread(
            thread, in: application.browser.core, spaceAccess: application.spaceAccess)
    }

    private func unlockedShareableSpaces() -> [SpaceModel] {
        OhmLiveStream.unlockedShareableSpaces(in: application.browser.core, spaceAccess: application.spaceAccess)
    }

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
