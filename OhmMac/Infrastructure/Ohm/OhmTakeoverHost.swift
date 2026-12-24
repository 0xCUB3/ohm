import AppKit
import Foundation
import OSLog
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost

/// Host-side coordinator for remote Live Page takeover and per-thread remote agent surfaces.
///
/// Enforces `LinkedTakeoverGate` on every open, frame emission, input batch, disconnect, Space lock,
/// permission downgrade, and completion. Emits video frames strictly over unicast to the owning
/// authenticated peer connection session — never broadcasts.
@MainActor
final class OhmTakeoverHost {
    // MARK: - Types

    @MainActor
    private enum ResolvedTarget {
        case tab(tabID: UUID, spaceID: UUID, page: BrowserPage, siteHost: String, title: String)
        case app(usedApp: OhmUsedApp, window: OhmMacComputerWindow, title: String)

        var kind: RemoteAgentSurface.Kind {
            switch self {
            case .tab: .tab
            case .app: .app
            }
        }

        var siteHost: String {
            switch self {
            case .tab(_, _, _, let host, _): host
            case .app(let app, _, _): app.app.name
            }
        }

        var title: String {
            switch self {
            case .tab(_, _, _, _, let title): title
            case .app(_, _, let title): title
            }
        }

        var contentSize: CGSize {
            switch self {
            case .tab(_, _, let page, _, _):
                let size = page.viewportSize
                return size.width >= 320 && size.height >= 240 ? size : CGSize(width: 1280, height: 800)
            case .app(_, let window, _):
                let size = window.boundsNow.size
                return size.width >= 100 && size.height >= 100 ? size : CGSize(width: 1024, height: 700)
            }
        }

        var captureSource: OhmTakeoverCapture.Source {
            switch self {
            case .tab(_, _, let page, _, _): .browserPage(page)
            case .app(let usedApp, let window, _): .appWindow(usedApp, window)
            }
        }

        var inputTarget: OhmTakeoverInput.Target {
            switch self {
            case .tab(_, _, let page, _, _): .browserPage(page)
            case .app(_, let window, _): .appWindow(window)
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
        let peerID: UUID
        let peerName: String
        let peerFingerprint: String
        let connectionSessionID: UUID
        var gate: LinkedTakeoverGate
        var credits: TakeoverCreditWindow
        var geometryGeneration: Int
        var lastContentSize: CGSize
        var lastHeartbeat: ContinuousClock.Instant
        let target: ResolvedTarget
        let capture: OhmTakeoverCapture
        let input: OhmTakeoverInput
        var watchdogTask: Task<Void, Never>?

        init(
            takeoverID: UUID,
            chatID: UUID,
            turnID: UUID?,
            approvalID: UUID?,
            isWaitingApproval: Bool,
            peer: PeerContext,
            gate: LinkedTakeoverGate,
            target: ResolvedTarget,
            capture: OhmTakeoverCapture
        ) {
            self.takeoverID = takeoverID
            self.chatID = chatID
            self.turnID = turnID
            self.approvalID = approvalID
            self.isWaitingApproval = isWaitingApproval
            self.peerID = peer.peerID
            self.peerName = peer.peerName
            self.peerFingerprint = peer.publicKeyFingerprint
            self.connectionSessionID = peer.sessionID
            self.gate = gate
            self.credits = TakeoverCreditWindow(maxInFlight: TakeoverWire.maxUnackedFrames)
            self.geometryGeneration = 1
            self.lastContentSize = target.contentSize
            self.lastHeartbeat = .now
            self.target = target
            self.capture = capture
            self.input = OhmTakeoverInput()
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
    /// Stable opaque UUID tokens for `OhmUsedApp` entries so raw PIDs / CGWindowIDs never leave the Mac.
    private var appSurfaceTokens: [String: UUID] = [:]

    // MARK: - Initializers

    init(
        application: BrowserMacApplication,
        bridge: OhmDeviceLinkBridge,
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
            onStop: { [weak self] request, peer in
                await self?.stop(request, peer: peer) ?? false
            }
        )
    }

    // MARK: - Actions - Remote Agent Surfaces

    private func listSurfaces(
        _ request: RemoteAgentSurfacesRequest,
        peer: PeerContext
    ) async -> RemoteAgentSurfacesResponse {
        guard peer.allowsRemoteTakeover, peer.effectiveScope >= .approve,
            let store = ask(),
            let thread = store.thread(request.chatID),
            isShareable(thread)
        else { return RemoteAgentSurfacesResponse(surfaces: []) }

        let workedTabIDs = Set(store.previewTabIDs[thread.id] ?? [])
        let workingTabID = store.previewTabIDs[thread.id]?.first
        let usedApps = OhmUsedApps.shared.apps(of: thread.id)
        let worksInApp = usedApps.contains { $0.phase == .working }
        let core = application.browser.core
        let spaces = core.state.workspaces.values
            .filter { $0.kind.keepsAppPreferences && !$0.kind.isPrivate }
            .flatMap(\.spaces.models)
            .filter { !application.spaceAccess.isLocked($0) }

        var surfaces: [RemoteAgentSurface] = []
        for space in spaces {
            for tab in space.tabs.models
            where tab.nativeView == nil && (tab.agentID == thread.id || workedTabIDs.contains(tab.id)) {
                let rawURL = tab.url.flatMap(URL.init(string:))
                let copiedURL = rawURL.flatMap { core.linkToCopy($0, title: tab.displayTitle).url }
                let host = copiedURL?.host() ?? rawURL?.host() ?? ""
                var previewData: Data?
                if request.includePreviews,
                    let page = application.pages.residentPage(
                        matching: .init(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
                {
                    previewData = await OhmTakeoverCapture.snapshotPreview(for: .browserPage(page))
                }
                surfaces.append(
                    RemoteAgentSurface(
                        id: tab.id,
                        kind: .tab,
                        title: tab.displayTitle.isEmpty ? (host.isEmpty ? "Page" : host) : tab.displayTitle,
                        siteHost: host.isEmpty ? nil : host,
                        urlString: copiedURL?.absoluteString,
                        bundleID: nil,
                        isWorking: thread.isRunning && tab.id == workingTabID && !worksInApp,
                        isAgentTab: tab.placement == .agent,
                        previewJPEG: previewData
                    )
                )
            }
        }

        for app in usedApps {
            let token = tokenForApp(app)
            var previewData: Data?
            if request.includePreviews, let window = app.window {
                previewData = await OhmTakeoverCapture.snapshotPreview(for: .appWindow(app, window))
            }
            surfaces.append(
                RemoteAgentSurface(
                    id: token,
                    kind: .app,
                    title: app.app.name,
                    siteHost: nil,
                    urlString: nil,
                    bundleID: app.app.bundleID,
                    isWorking: app.phase == .working,
                    isAgentTab: false,
                    previewJPEG: previewData
                )
            )
        }
        return RemoteAgentSurfacesResponse(surfaces: surfaces)
    }

    private func closeSurface(_ request: RemoteCloseSurfaceRequest, peer: PeerContext) -> Bool {
        guard peer.allowsRemoteTakeover, peer.effectiveScope >= .approve,
            let store = ask(),
            let thread = store.thread(request.chatID),
            isShareable(thread)
        else { return false }

        // Check agent tabs owned by this thread in unlocked, non-private Spaces.
        for space in unlockedShareableSpaces() {
            if let tab = space.tabs.models.first(where: {
                $0.id == request.surfaceID && $0.placement == .agent && $0.agentID == thread.id
            }) {
                if let active, case .tab(let activeTabID, _, _, _, _) = active.target, activeTabID == tab.id {
                    Task { await self.endSession(reason: .targetClosed) }
                }
                application.browser.closeSessionTab(tab.id, in: space.id)
                return true
            }
        }

        // Check used apps owned by this thread.
        if let app = OhmUsedApps.shared.apps(of: thread.id).first(where: { tokenForApp($0) == request.surfaceID }) {
            if let active, case .app(let activeApp, _, _) = active.target, activeApp.id == app.id {
                Task { await self.endSession(reason: .targetClosed) }
            }
            OhmUsedApps.shared.remove(app)
            return true
        }
        return false
    }

    // MARK: - Actions - Takeover Lifecycle

    private func open(_ request: TakeoverOpenRequest, peer: PeerContext) async throws -> TakeoverOpenResponse {
        guard let server else { throw DeviceLinkError.transportClosed }
        guard let store = ask(),
            let thread = store.thread(request.target.chatID),
            thread.hostDeviceID == nil
        else {
            throw DeviceLinkError.handshakeFailed("That chat isn’t available on this Mac.")
        }

        let isPrivateOrLocked = !isShareable(thread)
        let resolved = resolveTarget(request.target, in: thread, store: store)
        let isCurrentSession = await server.isSessionCurrent(
            fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID)
        let livePeer = bridge.device(fingerprint: peer.publicKeyFingerprint)
        let linked = livePeer != nil
        let permitted = (livePeer?.grantedScope ?? .tabsOnly) >= .approve && (livePeer?.allowsRemoteTakeover == true)

        var gate = LinkedTakeoverGate()
        let allowed = gate.open(
            linked: linked,
            permitted: permitted,
            currentSession: isCurrentSession,
            isPrivate: application.browser.isPrivateBrowsing || isPrivateOrLocked,
            isLocked: isPrivateOrLocked,
            surfaceOwnedByThread: resolved != nil
        )
        guard allowed, let resolved else {
            throw DeviceLinkError.handshakeFailed("This page isn’t available for remote Live Page.")
        }

        // Displace any prior takeover session cleanly before installing the new one.
        if active != nil {
            await endSession(reason: .sessionReplaced)
        }

        // For waiting sign-in approvals, keep the turn alive; for manual chat takeover, lease is already held by user.
        let takeoverID = UUID()
        let capture = OhmTakeoverCapture(
            source: resolved.target.captureSource,
            maxWidth: CGFloat(request.viewportWidth),
            prefersH264: request.prefersH264
        )
        let session = ActiveSession(
            takeoverID: takeoverID,
            chatID: thread.id,
            turnID: thread.turns.last?.id,
            approvalID: resolved.approvalID,
            isWaitingApproval: resolved.isWaitingApproval,
            peer: peer,
            gate: gate,
            target: resolved.target,
            capture: capture
        )
        active = session

        showHostNotice(for: session)
        startWatchdog(for: session)
        capture.start { [weak self, weak session] encoded, _ in
            guard let self, let session else { return false }
            return await self.emitFrame(encoded, for: session)
        }

        let hostName = await bridge.identity().name
        let size = resolved.target.contentSize
        return TakeoverOpenResponse(
            takeoverID: takeoverID,
            geometryGeneration: session.geometryGeneration,
            contentWidth: Int(size.width.rounded()),
            contentHeight: Int(size.height.rounded()),
            siteHost: resolved.target.siteHost,
            title: resolved.target.title,
            hostName: hostName,
            isWaitingApproval: resolved.isWaitingApproval,
            signInNeed: resolved.signInNeed,
            targetKind: resolved.target.kind,
            initialCredits: TakeoverWire.maxUnackedFrames
        )
    }

    private func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse {
        guard let session = active,
            session.takeoverID == request.takeoverID,
            session.peerFingerprint == peer.publicKeyFingerprint,
            session.connectionSessionID == peer.sessionID
        else {
            return TakeoverUpdateResponse(accepted: false, geometryGeneration: 0)
        }

        session.lastHeartbeat = .now
        if let ack = request.ackedFrameSequence {
            session.credits.acknowledge(ack)
        }
        if let width = request.viewportWidth {
            session.capture.updateViewport(width: CGFloat(width))
        }
        if request.requestKeyFrame {
            session.credits.requestKeyFrame()
            session.capture.requestKeyFrame()
        }

        // Detect live target resize and bump geometry generation.
        let currentSize = session.target.contentSize
        if abs(currentSize.width - session.lastContentSize.width) >= 2
            || abs(currentSize.height - session.lastContentSize.height) >= 2
        {
            session.lastContentSize = currentSize
            session.geometryGeneration += 1
            session.credits.requestKeyFrame()
            session.capture.requestKeyFrame()
        }

        let targetAlive = isTargetStillValid(session)
        let sameGeneration = request.geometryGeneration == session.geometryGeneration
        if !request.events.isEmpty {
            let inputAllowed = session.gate.authorizeInput(
                sameTarget: targetAlive, sameGeneration: sameGeneration)
            guard inputAllowed else {
                return TakeoverUpdateResponse(
                    accepted: false,
                    geometryGeneration: session.geometryGeneration,
                    textInputFocused: false,
                    rejectedStaleGeometry: !sameGeneration
                )
            }
            await session.input.apply(request.events, to: session.target.inputTarget)
            session.capture.nudge()
        }

        let focused = await session.input.isTextInputFocused(on: session.target.inputTarget)
        return TakeoverUpdateResponse(
            accepted: targetAlive,
            geometryGeneration: session.geometryGeneration,
            textInputFocused: focused,
            rejectedStaleGeometry: false
        )
    }

    private func submitCode(
        _ request: TakeoverSubmitCodeRequest,
        peer: PeerContext
    ) async -> TakeoverSubmitCodeResponse {
        guard let server else { return TakeoverSubmitCodeResponse(accepted: false, errorMessage: "Host unavailable.") }
        guard let store = ask(),
            let thread = store.thread(request.chatID),
            thread.hostDeviceID == nil,
            isShareable(thread),
            let turn = thread.turns.last,
            let approval = turn.pendingApprovals.first(where: { $0.id == request.approvalID && $0.asksToSignIn })
        else {
            return TakeoverSubmitCodeResponse(
                accepted: false, errorMessage: "That sign-in request is no longer active.")
        }

        let livePeer = bridge.device(fingerprint: peer.publicKeyFingerprint)
        let isCurrent = await server.isSessionCurrent(
            fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID)
        var gate = LinkedTakeoverGate()
        let allowed = gate.open(
            linked: livePeer != nil,
            permitted: (livePeer?.grantedScope ?? .tabsOnly) >= .approve && (livePeer?.allowsRemoteTakeover == true),
            currentSession: isCurrent,
            isPrivate: application.browser.isPrivateBrowsing,
            isLocked: !isShareable(thread),
            surfaceOwnedByThread: true
        )
        guard allowed,
            let resolved = resolveTarget(
                .approval(chatID: thread.id, approvalID: approval.id), in: thread, store: store),
            case .tab(_, _, let page, let siteHost, _) = resolved.target
        else {
            return TakeoverSubmitCodeResponse(accepted: false, errorMessage: "Could not reach that sign-in page.")
        }

        let input = OhmTakeoverInput()
        let injected = await input.submitCode(request.code, into: page)
        guard injected else {
            return TakeoverSubmitCodeResponse(
                accepted: false,
                errorMessage: "Could not find a code field on the page. Open Page to enter it directly.")
        }

        // Resolve only this exact waiting turn with a secret-free receipt (never logs or stores the code!).
        let sameTurn = store.thread(thread.id)?.turns.last?.id == turn.id
        if gate.complete(personDone: true, sameTurn: sameTurn) {
            store.recordTakeoverReceipt(
                in: thread.id,
                summary: String(localized: "Entered verification code from \(peer.peerName)"),
                detail: siteHost.isEmpty ? nil : siteHost
            )
            store.answer(approval.id, allowed: true)
        }
        return TakeoverSubmitCodeResponse(accepted: true)
    }

    private func stop(_ request: TakeoverStopRequest, peer: PeerContext) async -> Bool {
        guard let session = active,
            session.takeoverID == request.takeoverID,
            session.peerFingerprint == peer.publicKeyFingerprint,
            session.connectionSessionID == peer.sessionID
        else { return false }

        let store = ask()
        let currentTurnID = store?.thread(session.chatID)?.turns.last?.id
        let sameTurn = (session.turnID != nil && session.turnID == currentTurnID)
        let shouldResumeApproval =
            session.isWaitingApproval
            && session.gate.complete(personDone: request.personDone, sameTurn: sameTurn)

        await endSession(reason: request.personDone ? .userDone : .userClosed, notifyPeer: false)

        if shouldResumeApproval, let approvalID = session.approvalID, let store {
            store.recordTakeoverReceipt(
                in: session.chatID,
                summary: String(localized: "Completed handoff on \(session.peerName)"),
                detail: session.target.siteHost.isEmpty ? nil : session.target.siteHost
            )
            store.answer(approvalID, allowed: true)
        }
        return true
    }

    /// Terminates any active takeover session owned by `(fingerprint, sessionID)` immediately on disconnect,
    /// session replacement, peer revocation, or permission downgrade. Never auto-resumes any waiting agent.
    func handleSessionEnded(fingerprint: String, sessionID: UUID, peerID: UUID) async {
        guard let session = active else { return }
        guard
            session.peerFingerprint == fingerprint
                && (session.connectionSessionID == sessionID || session.peerID == peerID)
        else { return }
        session.gate.disconnect()
        await endSession(reason: .disconnected, notifyPeer: false)
    }

    /// Terminates any active takeover session immediately (e.g., host stopped hosting or Space locked).
    func stopAll(reason: TakeoverEndReason = .hostStopped) async {
        guard active != nil else { return }
        active?.gate.revoke()
        await endSession(reason: reason, notifyPeer: reason != .disconnected)
    }

    // MARK: - Actions - Frame Delivery & Watchdog

    private func emitFrame(_ encoded: OhmTakeoverEncoder.EncodedFrame, for session: ActiveSession) async -> Bool {
        guard active === session, let server else { return false }
        guard session.credits.hasCredit else {
            session.credits.requestKeyFrame()
            return false
        }

        let livePeer = bridge.device(fingerprint: session.peerFingerprint)
        let isCurrent = await server.isSessionCurrent(
            fingerprint: session.peerFingerprint, sessionID: session.connectionSessionID)
        let thread = ask()?.thread(session.chatID)
        let shareable = thread.map(isShareable) ?? false
        let targetAlive = isTargetStillValid(session)

        let frameAllowed = session.gate.authorizeFrame(
            linked: livePeer != nil,
            permitted: (livePeer?.grantedScope ?? .tabsOnly) >= .approve && (livePeer?.allowsRemoteTakeover == true),
            currentSession: isCurrent,
            isPrivate: application.browser.isPrivateBrowsing || !shareable,
            isLocked: !shareable,
            surfaceOwnedByThread: targetAlive
        )
        guard frameAllowed else {
            let reason: TakeoverEndReason =
                !shareable ? .spaceLocked : !targetAlive ? .targetClosed : .permissionRevoked
            await endSession(reason: reason, notifyPeer: reason == .spaceLocked || reason == .targetClosed)
            return false
        }

        guard let sequence = session.credits.consumeCredit(isKeyFrame: encoded.isKeyFrame) else {
            return false
        }
        let focused = await session.input.isTextInputFocused(on: session.target.inputTarget)
        let frameEvent = TakeoverFrameEvent(
            takeoverID: session.takeoverID,
            sequence: sequence,
            geometryGeneration: session.geometryGeneration,
            encoding: encoded.encoding,
            isKeyFrame: encoded.isKeyFrame,
            width: encoded.width,
            height: encoded.height,
            sps: encoded.sps,
            pps: encoded.pps,
            payload: encoded.payload,
            textInputFocused: focused
        )
        guard let wire = try? TakeoverWire.encodeFrame(frameEvent) else { return false }

        // STRICT UNICAST — never broadcastEvent!
        let sent = await server.emitUnicastEvent(
            wire,
            toPeerFingerprint: session.peerFingerprint,
            sessionID: session.connectionSessionID,
            requiredScope: .approve,
            requiresRemoteTakeover: true
        )
        if !sent {
            session.gate.disconnect()
            await endSession(reason: .disconnected, notifyPeer: false)
        }
        return sent
    }

    private func startWatchdog(for session: ActiveSession) {
        session.watchdogTask?.cancel()
        session.watchdogTask = Task { [weak self, weak session] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, let session, self.active === session else { return }
                if ContinuousClock.now - session.lastHeartbeat >= TakeoverWire.leaseTimeout {
                    session.gate.disconnect()
                    await self.endSession(reason: .timedOut, notifyPeer: true)
                    return
                }
                if !self.isTargetStillValid(session) {
                    await self.endSession(reason: .targetClosed, notifyPeer: true)
                    return
                }
                if let thread = self.ask()?.thread(session.chatID), !self.isShareable(thread) {
                    await self.endSession(reason: .spaceLocked, notifyPeer: true)
                    return
                }
            }
        }
    }

    private func endSession(reason: TakeoverEndReason, notifyPeer: Bool = true) async {
        guard let session = active else { return }
        active = nil
        session.watchdogTask?.cancel()
        session.watchdogTask = nil
        session.capture.stop()
        session.input.releaseHeldInputs(on: session.target.inputTarget)

        if notifyPeer, let server,
            let wire = try? TakeoverWire.encodeEnded(TakeoverEndedEvent(takeoverID: session.takeoverID, reason: reason))
        {
            _ = await server.emitUnicastEvent(
                wire,
                toPeerFingerprint: session.peerFingerprint,
                sessionID: session.connectionSessionID,
                requiredScope: .approve,
                requiresRemoteTakeover: false
            )
        }
    }

    private func showHostNotice(for session: ActiveSession) {
        let notice = BrowserNotice(
            message: String(localized: "\(session.peerName) is using this page"),
            systemImage: "rectangle.inset.filled.and.person.filled",
            action: BrowserNoticeAction(title: String(localized: "Stop")) { [weak self] in
                Task { @MainActor in
                    await self?.stopAll(reason: .hostStopped)
                }
            }
        )
        BrowserNoticeCenter.shared.post(notice)
    }

    // MARK: - Actions - Target Resolution

    private func resolveTarget(
        _ ref: TakeoverTargetRef,
        in thread: BrowserAskThread,
        store: AskSessionStore
    ) -> (target: ResolvedTarget, approvalID: UUID?, isWaitingApproval: Bool, signInNeed: SignInNeed?)? {
        switch ref {
        case .approval(_, let approvalID):
            guard let approval = thread.turns.last?.pendingApprovals.first(where: { $0.id == approvalID }) else {
                return nil
            }
            if let tabID = approval.tabID ?? thread.boundTabID ?? store.previewTabIDs[thread.id]?.first,
                let resolved = resolveTab(tabID)
            {
                return (resolved, approval.id, approval.asksToSignIn, approval.signInNeed)
            }
            if let app = OhmUsedApps.shared.apps(of: thread.id).first, let window = app.window {
                return (.app(usedApp: app, window: window, title: app.app.name), approval.id, false, nil)
            }
            return nil

        case .surface(_, let surfaceID):
            let worked = Set(store.previewTabIDs[thread.id] ?? [])
            if let resolved = resolveOwnedTab(surfaceID, threadID: thread.id, workedTabIDs: worked) {
                return (resolved, nil, false, nil)
            }
            if let app = OhmUsedApps.shared.apps(of: thread.id).first(where: { tokenForApp($0) == surfaceID }),
                let window = app.window
            {
                return (.app(usedApp: app, window: window, title: app.app.name), nil, false, nil)
            }
            return nil

        case .chat:
            if let tabID = thread.boundTabID ?? store.previewTabIDs[thread.id]?.first,
                let resolved = resolveTab(tabID)
            {
                return (resolved, nil, false, nil)
            }
            if let app = OhmUsedApps.shared.apps(of: thread.id).first, let window = app.window {
                return (.app(usedApp: app, window: window, title: app.app.name), nil, false, nil)
            }
            return nil
        }
    }

    private func resolveOwnedTab(_ tabID: UUID, threadID: UUID, workedTabIDs: Set<UUID>) -> ResolvedTarget? {
        for space in unlockedShareableSpaces() {
            guard
                let tab = space.tabs.models.first(where: {
                    $0.id == tabID && $0.nativeView == nil && ($0.agentID == threadID || workedTabIDs.contains($0.id))
                })
            else { continue }
            guard let page = application.pages.agentPage(for: tab, in: space) else { return nil }
            let host = tab.url.flatMap(URL.init(string:))?.host() ?? ""
            return .tab(tabID: tab.id, spaceID: space.id, page: page, siteHost: host, title: tab.displayTitle)
        }
        return nil
    }

    private func resolveTab(_ tabID: UUID) -> ResolvedTarget? {
        for space in unlockedShareableSpaces() {
            guard let tab = space.tabs.models.first(where: { $0.id == tabID && $0.nativeView == nil }) else {
                continue
            }
            guard let page = application.pages.agentPage(for: tab, in: space) else { return nil }
            let host = tab.url.flatMap(URL.init(string:))?.host() ?? ""
            return .tab(tabID: tab.id, spaceID: space.id, page: page, siteHost: host, title: tab.displayTitle)
        }
        return nil
    }

    private func isTargetStillValid(_ session: ActiveSession) -> Bool {
        switch session.target {
        case .tab(let tabID, let spaceID, _, _, _):
            guard let space = unlockedShareableSpaces().first(where: { $0.id == spaceID }) else { return false }
            return space.tabs.models.contains(where: { $0.id == tabID && $0.nativeView == nil })
        case .app(let usedApp, _, _):
            return usedApp.window != nil
                && OhmUsedApps.shared.apps(of: session.chatID).contains(where: { $0.id == usedApp.id })
        }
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
