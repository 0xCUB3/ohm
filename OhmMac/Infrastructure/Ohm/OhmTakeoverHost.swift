import AppKit
import Foundation
import OSLog
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost

/// Host-side coordinator for remote Live Page takeover and per-thread remote agent surfaces.
/// Enforces `LinkedTakeoverGate` on every open, frame, input batch, disconnect, lock, and completion,
/// and emits video frames strictly over unicast to the owning authenticated peer session.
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
        }

        let source: Source
        let siteHost: String
        let title: String

        var kind: RemoteAgentSurface.Kind {
            if case .tab = source { .tab } else { .app }
        }
        var contentSize: CGSize {
            switch source {
            case .tab(_, _, let page):
                let s = page.viewportSize
                return s.width >= 320 && s.height >= 240 ? s : CGSize(width: 1280, height: 800)
            case .app(_, let window):
                let s = window.boundsNow.size
                return s.width >= 100 && s.height >= 100 ? s : CGSize(width: 1024, height: 700)
            }
        }
        var captureSource: OhmTakeoverCapture.Source {
            switch source {
            case .tab(_, _, let page): .browserPage(page)
            case .app(let usedApp, let window): .appWindow(usedApp, window)
            }
        }
        var inputTarget: OhmTakeoverInput.Target {
            switch source {
            case .tab(_, _, let page): .browserPage(page)
            case .app(_, let window): .appWindow(window)
            }
        }
    }

    @MainActor
    private final class ActiveSession {
        let takeoverID: UUID
        let chatID: UUID
        let turnID: UUID?
        let approvalID: UUID?
        let isWaitingApproval: Bool
        let peer: PeerContext
        var gate: LinkedTakeoverGate
        var credits = TakeoverCreditWindow(maxInFlight: TakeoverWire.maxUnackedFrames)
        var geometryGeneration = 1
        var lastContentSize: CGSize
        var lastHeartbeat = ContinuousClock.Instant.now
        let target: ResolvedTarget
        let capture: OhmTakeoverCapture
        let input = OhmTakeoverInput()
        var applying = false
        private var focusProbe: Task<Bool, Never>?
        private var focusDocument = -1
        private weak var focusResponder: NSResponder?
        private var focusExpiry = ContinuousClock.now
        var watchdogTask: Task<Void, Never>?

        init(
            takeoverID: UUID, chatID: UUID, turnID: UUID?, approvalID: UUID?, isWaitingApproval: Bool,
            peer: PeerContext, gate: LinkedTakeoverGate, target: ResolvedTarget, capture: OhmTakeoverCapture
        ) {
            self.takeoverID = takeoverID
            self.chatID = chatID
            self.turnID = turnID
            self.approvalID = approvalID
            self.isWaitingApproval = isWaitingApproval
            self.peer = peer
            self.gate = gate
            self.lastContentSize = target.contentSize
            self.target = target
            self.capture = capture
        }

        func checkSize() {
            let size = target.contentSize
            guard size != lastContentSize else { return }
            lastContentSize = size
            geometryGeneration += 1
            credits.requestKeyFrame()
            capture.requestKeyFrame()
        }

        func invalidateFocus() {
            focusProbe?.cancel()
            focusProbe = nil
        }

        func textFocus() async -> Bool {
            guard case .tab(_, _, let page) = target.source else { return false }
            let responder = page.nativeView.window?.firstResponder
            // DOM focus can also change without an AppKit responder change.
            if focusDocument != page.committedNavigationCount || focusResponder !== responder || .now >= focusExpiry {
                invalidateFocus()
            }
            if focusProbe == nil {
                focusDocument = page.committedNavigationCount
                focusResponder = responder
                focusExpiry = .now + .milliseconds(750)
                focusProbe = Task { [input, target] in await input.isTextInputFocused(on: target.inputTarget) }
            }
            guard let probe = focusProbe else { return false }
            let result = await probe.value
            return focusProbe == probe && focusDocument == page.committedNavigationCount && result
        }
    }

    // MARK: - Static Variables

    nonisolated private static let logger = Logger(subsystem: "app.ohm.browser", category: "TakeoverHost")

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let bridge: OhmDeviceLinkBridge
    private let ask: @MainActor () -> AskSessionStore?
    private weak var server: DeviceLinkHostServer?
    private var active: ActiveSession?
    /// Stable opaque UUID tokens for `OhmUsedApp` entries so raw PIDs and CGWindowIDs never leave the Mac.
    private var appSurfaceTokens: [String: UUID] = [:]

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, bridge: OhmDeviceLinkBridge,
        ask: @escaping @MainActor () -> AskSessionStore?
    ) {
        self.application = application
        self.bridge = bridge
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
            let surface: RemoteAgentSurface
        }
        struct CapturedApp {
            let appID: String
            let surface: RemoteAgentSurface
        }

        var capturedTabs: [CapturedTab] = []
        var capturedApps: [CapturedApp] = []
        for space in unlockedShareableSpaces() {
            for tab in space.tabs.models
            where tab.nativeView == nil && (tab.agentID == thread.id || workedTabIDs.contains(tab.id)) {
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
                        $0.id == tab.id && $0.nativeView == nil && $0.url == capturedURL
                            && ($0.agentID == liveThread.id || liveWorkedTabIDs.contains($0.id))
                    })
                else { continue }
                let liveRawURL = liveTab.url.flatMap(URL.init(string:))
                let liveCopiedURL = liveRawURL.flatMap { core.linkToCopy($0, title: liveTab.displayTitle).url }
                let liveHost = liveCopiedURL?.host() ?? liveRawURL?.host() ?? ""
                let liveWorkingTabID = liveStore.previewTabIDs[liveThread.id]?.first
                let liveWorksInApp = OhmUsedApps.shared.apps(of: liveThread.id).contains { $0.phase == .working }
                let surface = RemoteAgentSurface(
                    id: liveTab.id, kind: .tab,
                    title: liveTab.displayTitle.isEmpty
                        ? (liveHost.isEmpty ? "Page" : liveHost) : liveTab.displayTitle,
                    siteHost: liveHost.isEmpty ? nil : liveHost, urlString: liveCopiedURL?.absoluteString,
                    bundleID: nil,
                    isWorking: liveThread.isRunning && liveTab.id == liveWorkingTabID && !liveWorksInApp,
                    isAgentTab: liveTab.placement == .agent, previewJPEG: previewJPEG)
                capturedTabs.append(
                    CapturedTab(spaceID: space.id, tabID: liveTab.id, url: capturedURL, surface: surface))
            }
        }
        for app in usedApps {
            let previewJPEG = await preview(app.window.map { .appWindow(app, $0) })
            // Revalidate authorization, Space lock, Private Browsing, and app association after async capture.
            guard await isSessionCurrent(for: peer),
                let (_, liveThread) = shareableThread(request.chatID, for: peer)
            else {
                return RemoteAgentSurfacesResponse(surfaces: [])
            }
            guard let liveApp = OhmUsedApps.shared.apps(of: liveThread.id).first(where: { $0.id == app.id }) else {
                continue
            }
            let surface = RemoteAgentSurface(
                id: tokenForApp(liveApp), kind: .app, title: liveApp.app.name, siteHost: nil, urlString: nil,
                bundleID: liveApp.app.bundleID, isWorking: liveApp.phase == .working, isAgentTab: false,
                previewJPEG: previewJPEG)
            capturedApps.append(CapturedApp(appID: liveApp.id, surface: surface))
        }
        // Final batch revalidation so earlier previews are dropped if their Space locked, URL changed, or ownership changed during later captures.
        guard await isSessionCurrent(for: peer),
            let (finalStore, finalThread) = shareableThread(request.chatID, for: peer)
        else {
            return RemoteAgentSurfacesResponse(surfaces: [])
        }
        let finalSpaces = Dictionary(uniqueKeysWithValues: unlockedShareableSpaces().map { ($0.id, $0) })
        let finalWorkedTabIDs = Set(finalStore.previewTabIDs[finalThread.id] ?? [])
        let finalAppIDs = Set(OhmUsedApps.shared.apps(of: finalThread.id).map(\.id))
        var surfaces: [RemoteAgentSurface] = []
        surfaces.reserveCapacity(capturedTabs.count + capturedApps.count)
        for item in capturedTabs {
            guard let space = finalSpaces[item.spaceID],
                space.tabs.models.contains(where: {
                    $0.id == item.tabID && $0.nativeView == nil && $0.url == item.url
                        && ($0.agentID == finalThread.id || finalWorkedTabIDs.contains($0.id))
                })
            else { continue }
            surfaces.append(item.surface)
        }
        for item in capturedApps where finalAppIDs.contains(item.appID) {
            surfaces.append(item.surface)
        }
        return RemoteAgentSurfacesResponse(surfaces: surfaces)
    }

    private func closeSurface(_ request: RemoteCloseSurfaceRequest, peer: PeerContext) -> Bool {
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
        guard let store = ask(), let thread = store.thread(request.target.chatID), thread.hostDeviceID == nil else {
            throw DeviceLinkError.handshakeFailed("That chat isn’t available on this Mac.")
        }
        let previous = active
        let isPrivateOrLocked = !isShareable(thread)
        let resolved = resolveTarget(request.target, in: thread, store: store)
        let gate = await openGate(
            for: peer, on: server, isPrivate: application.browser.isPrivateBrowsing || isPrivateOrLocked,
            isLocked: isPrivateOrLocked, owned: resolved != nil)
        guard let gate, let resolved, active === previous, shareableThread(thread.id, for: peer) != nil else {
            throw DeviceLinkError.handshakeFailed("This page isn’t available for remote Live Page.")
        }
        let takeoverID = UUID()
        let capture = OhmTakeoverCapture(
            source: resolved.target.captureSource, maxWidth: CGFloat(request.viewportWidth),
            prefersH264: request.prefersH264)
        if let previous { await endSession(previous, reason: .sessionReplaced) }
        guard await isSessionCurrent(for: peer), active == nil,
            shareableThread(thread.id, for: peer) != nil
        else {
            capture.stop()
            throw DeviceLinkError.transportClosed
        }
        let session = ActiveSession(
            takeoverID: takeoverID, chatID: thread.id, turnID: thread.turns.last?.id,
            approvalID: resolved.approvalID, isWaitingApproval: resolved.isWaitingApproval,
            peer: peer, gate: gate, target: resolved.target, capture: capture)
        guard capture.isActive, isTargetStillValid(session) else {
            capture.stop()
            throw DeviceLinkError.transportClosed
        }
        active = session

        showHostNotice(for: session)
        startWatchdog(for: session)
        capture.onFailure = { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session, self.active === session else { return }
                await self.endSession(session, reason: .hostStopped)
            }
        }
        capture.start(
            hasCredit: { [weak session] in session?.credits.hasCredit == true },
            onFrame: {
                [weak self, weak session] encoded, _ in
                guard let self, let session else { return false }
                return await self.emitFrame(encoded, for: session)
            })
        let size = resolved.target.contentSize
        return TakeoverOpenResponse(
            takeoverID: takeoverID, geometryGeneration: session.geometryGeneration,
            contentWidth: Int(size.width.rounded()), contentHeight: Int(size.height.rounded()),
            siteHost: resolved.target.siteHost, title: resolved.target.title,
            hostName: await bridge.identity().name, isWaitingApproval: resolved.isWaitingApproval,
            signInNeed: resolved.signInNeed, targetKind: resolved.target.kind,
            initialCredits: TakeoverWire.maxUnackedFrames)
    }

    private func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse {
        guard let session = ownedSession(request.takeoverID, peer: peer) else {
            return TakeoverUpdateResponse(accepted: false, geometryGeneration: 0)
        }
        let denied = TakeoverUpdateResponse(accepted: false, geometryGeneration: session.geometryGeneration)
        guard await authorize(session, peer: peer) else { return denied }
        session.lastHeartbeat = .now
        if let ack = request.ackedFrameSequence, ack <= session.credits.lastSentSequence {
            let blocked = !session.credits.hasCredit
            session.credits.acknowledge(ack)
            if blocked && session.credits.hasCredit { session.capture.creditAvailable() }
        }
        if let width = request.viewportWidth { session.capture.updateViewport(width: CGFloat(width)) }
        session.checkSize()
        if request.requestKeyFrame {
            session.credits.requestKeyFrame()
            session.capture.requestKeyFrame()
        }
        if !request.events.isEmpty {
            guard !session.applying else { return denied }
            session.applying = true
            defer { session.applying = false }
            let applied = await session.input.apply(request.events, to: session.target.inputTarget) {
                guard await self.authorize(session, peer: peer) else { return false }
                session.checkSize()
                return session.gate.authorizeInput(
                    sameTarget: true, sameGeneration: request.geometryGeneration == session.geometryGeneration)
            }
            guard applied else {
                session.input.releaseActiveInputs(on: session.target.inputTarget)
                return .init(
                    accepted: false, geometryGeneration: session.geometryGeneration,
                    rejectedStaleGeometry: request.geometryGeneration != session.geometryGeneration)
            }
            if request.events.contains(where: { $0.kind != .pointerMove && $0.kind != .scroll }) {
                session.invalidateFocus()
            }
            session.capture.nudge()
        }
        let focused = await session.textFocus()
        guard await authorize(session, peer: peer) else { return denied }
        return .init(accepted: true, geometryGeneration: session.geometryGeneration, textInputFocused: focused)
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
                detail: session.target.siteHost, store: store)
        }
        return true
    }

    /// Terminates any active session owned by `(fingerprint, sessionID)` immediately without auto-resuming agents.
    func handleSessionEnded(fingerprint: String, sessionID: UUID, peerID: UUID) async {
        guard let session = active,
            session.peer.publicKeyFingerprint == fingerprint
                && session.peer.sessionID == sessionID && session.peer.peerID == peerID
        else { return }
        session.gate.disconnect()
        await endSession(session, reason: .disconnected, notifyPeer: false)
    }

    func stopAll(reason: TakeoverEndReason = .hostStopped) async {
        guard let active else { return }
        active.gate.revoke()
        await endSession(active, reason: reason, notifyPeer: reason != .disconnected)
    }

    // MARK: - Actions - Frame Delivery & Watchdog

    private func emitFrame(_ encoded: OhmTakeoverEncoder.EncodedFrame, for session: ActiveSession) async -> Bool {
        guard active === session, let server else { return false }
        guard session.credits.hasCredit else {
            session.credits.requestKeyFrame()
            return false
        }
        let focused = await session.textFocus()
        guard active === session else { return false }
        let status = await livePeerStatus(
            fingerprint: session.peer.publicKeyFingerprint, sessionID: session.peer.sessionID, on: server)
        guard active === session, self.server === server, session.capture.isActive else { return false }
        let shareable = ask()?.thread(session.chatID).map(isShareable) ?? false
        let targetAlive = isTargetStillValid(session)
        let frameAllowed = session.gate.authorizeFrame(
            linked: status.linked,
            permitted: Self.permitsAccess(
                sameSession: active === session && status.current,
                permitted: status.permitted && permitted(session.peer), shareable: shareable, owned: targetAlive),
            currentSession: status.current,
            isPrivate: application.browser.isPrivateBrowsing || !shareable,
            isLocked: !shareable, surfaceOwnedByThread: targetAlive)
        guard frameAllowed else {
            let reason: TakeoverEndReason =
                !shareable ? .spaceLocked : !targetAlive ? .targetClosed : .permissionRevoked
            await endSession(session, reason: reason, notifyPeer: reason == .spaceLocked || reason == .targetClosed)
            return false
        }
        session.checkSize()
        guard session.capture.frameIsCurrent else { return false }
        guard let sequence = session.credits.consumeCredit(isKeyFrame: encoded.isKeyFrame) else { return false }
        let frameEvent = TakeoverFrameEvent(
            takeoverID: session.takeoverID, sequence: sequence, geometryGeneration: session.geometryGeneration,
            encoding: encoded.encoding, isKeyFrame: encoded.isKeyFrame, width: encoded.width, height: encoded.height,
            sps: encoded.sps, pps: encoded.pps, payload: encoded.payload,
            textInputFocused: focused)
        guard let wire = try? TakeoverWire.encodeFrame(frameEvent) else { return false }
        // Strict unicast — never broadcastEvent.
        let sent = await unicast(wire, to: session, requiresTakeover: true)
        if !sent, active === session {
            session.gate.disconnect()
            await endSession(session, reason: .disconnected, notifyPeer: false)
        }
        return sent
    }

    private func startWatchdog(for session: ActiveSession) {
        session.watchdogTask?.cancel()
        session.watchdogTask = Task { [weak self, weak session] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, let session, self.active === session else { return }
                let reason: TakeoverEndReason?
                if ContinuousClock.now - session.lastHeartbeat >= TakeoverWire.leaseTimeout {
                    session.gate.disconnect()
                    reason = .timedOut
                } else if !self.isTargetStillValid(session) {
                    reason = .targetClosed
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
        session.invalidateFocus()
        session.watchdogTask?.cancel()
        session.watchdogTask = nil
        session.capture.stop()
        session.input.releaseHeldInputs(on: session.target.inputTarget)
        if notifyPeer,
            let wire = try? TakeoverWire.encodeEnded(TakeoverEndedEvent(takeoverID: session.takeoverID, reason: reason))
        {
            _ = await unicast(wire, to: session, requiresTakeover: false)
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
        BrowserNoticeCenter.shared.post(
            BrowserNotice(
                message: String(localized: "\(session.peer.peerName) is using this page"),
                systemImage: "rectangle.inset.filled.and.person.filled",
                action: BrowserNoticeAction(title: String(localized: "Stop")) { [weak self, weak session] in
                    Task { @MainActor in
                        if let session { await self?.endSession(session, reason: .hostStopped) }
                    }
                }))
    }

    // MARK: - Actions - Target Resolution

    private func resolveTarget(
        _ ref: TakeoverTargetRef, in thread: BrowserAskThread, store: AskSessionStore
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
                    $0.id == tabID && $0.nativeView == nil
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
                let tab = space.tabs.models.first(where: { $0.id == tabID && $0.nativeView == nil }),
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
        application.browser.core.state.workspaces.values
            .filter { $0.kind.keepsAppPreferences && !$0.kind.isPrivate }
            .flatMap(\.spaces.models)
            .filter { !application.spaceAccess.isLocked($0) }
    }

    private func tokenForApp(_ app: OhmUsedApp) -> UUID {
        if let existing = appSurfaceTokens[app.id] { return existing }
        let created = UUID()
        appSurfaceTokens[app.id] = created
        return created
    }
}
