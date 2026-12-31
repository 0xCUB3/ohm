import AppKit
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// A single local decision owns the catalog and any stream opened from it, independently of Ask.
@MainActor
final class OhmScreenShareHost: NSObject, ScreenShareHosting {
    // MARK: - Types

    private enum Handle {
        case display(CGDirectDisplayID)
        case window(CGWindowID, pid_t)
        case tab(UUID, UUID)
    }

    @MainActor
    private final class Grant {
        let requestID: UUID
        let peer: PeerContext
        let id = UUID()
        var mode: ScreenShareMode?
        var authenticated = false
        var persistedControl = false
        /// Whether someone here allowed it control just this once.
        var once: OhmReconnectAllowance.Control?
        /// Whether any video of it ever reached the viewer.
        var hasStreamed = false
        var endReason: TakeoverEndReason?
        var catalog: ScreenShareCatalog?
        var handles: [ScreenShareTarget: Handle] = [:]
        /// Asking for consent has a limit of its own, which comes first.
        var expires = ContinuousClock.now + OhmScreenShareHost.consentTime + .seconds(30)
        var changing = false

        init(request: ScreenShareRequest, peer: PeerContext) {
            requestID = request.requestID
            self.peer = peer
        }
    }

    private enum Consent {
        case always
        case once
        case declined
        /// Nobody answered in time, or what asked is gone.
        case unanswered
    }

    /// What a chosen source turned out to be, before anything changes for it.
    private struct Selection {
        let target: OhmTakeoverInput.Target
        let source: OhmTakeoverCapture.Source
        let title: String
        var isSameProcess = true
        var shield: (OhmDesktopShield, covering: OhmDesktopShield.Coverage)?
        /// Whether it may be shown at all.
        let isEligible: @MainActor () -> Bool
        /// Whether it is there right now. A display that changes its mode is away for a moment.
        var isPresent: @MainActor () -> Bool = { true }
    }

    @MainActor
    private final class Stream {
        let live: OhmLiveStream
        let selection: Selection
        /// Seconds the display has been away.
        var absence = 0

        var id: UUID { live.id }
        var input: OhmTakeoverInput { live.input }
        var target: OhmTakeoverInput.Target { live.target }
        var capture: OhmTakeoverCapture { live.capture }
        var generation: Int { live.generation }
        var size: CGSize { live.lastContentSize }

        init(id: UUID, generation: Int, selection: Selection, capture: OhmTakeoverCapture) {
            live = OhmLiveStream(id: id, generation: generation, target: selection.target, capture: capture)
            self.selection = selection
        }

        func close() {
            selection.shield?.0.stop()
            live.close()
        }
    }

    // MARK: - Static Variables

    /// How long someone here has to answer whether they allow control.
    private static let consentTime: Duration = .seconds(90)
    /// How long a viewer has to choose what to look at.
    private static let selectionTime: Duration = .seconds(90)
    private static let longestAbsence = 5

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let bridge: OhmDeviceLinkBridge
    private let sessions: OhmLiveSessions
    private let gate = LinkedScreenShareGate()
    private weak var server: DeviceLinkHostServer?
    private var grant: Grant?
    private var active: Stream?
    private var allowance = OhmReconnectAllowance()
    private var statusItem: NSStatusItem?
    private var consentSheet: NSAlert?
    private var consentPanel: NSPanel?
    private var consentContinuation: CheckedContinuation<NSApplication.ModalResponse, Never>?
    private var watchdog: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    // MARK: - Initializers

    init(application: BrowserMacApplication, bridge: OhmDeviceLinkBridge, sessions: OhmLiveSessions) {
        self.application = application
        self.bridge = bridge
        self.sessions = sessions
        super.init()
        bridge.screenSharingChanged = { [weak self] id, allowed in
            guard let self, !allowed else { return }
            allowance.discard(for: id)
            if grant?.peer.peerID == id { end(.permissionRevoked) }
        }
        bridge.screenControlChanged = { [weak self] id, allowed in
            guard let self, !allowed else { return }
            allowance.discard(for: id)
            if let grant, grant.peer.peerID == id, grant.mode == .control { end(.permissionRevoked) }
        }
    }

    // MARK: - Actions - Consent

    func attach(server: DeviceLinkHostServer) -> ScreenShareLinkCapability {
        self.server = server
        if observers.isEmpty { observeSession() }
        return ScreenShareLinkCapability(host: self)
    }

    private var hasAccessibility: Bool {
        BrowserSystemPermissionMonitor.shared.source.isAllowedSync(.accessibility)
    }

    private var hasScreenRecording: Bool {
        BrowserSystemPermissionMonitor.shared.source.isAllowedSync(.screenRecording)
    }

    private var unlocked: Bool {
        guard let presence = bridge.localPresence?() else { return false }
        return presence.awake && presence.unlocked
    }

    private func permitted(_ peer: PeerContext) -> Bool {
        guard peer.effectiveScope >= .approve, peer.allowsScreenSharing,
            let device = bridge.device(fingerprint: peer.publicKeyFingerprint)
        else { return false }
        return device.id == peer.peerID && device.grantedScope >= .approve && device.allowsScreenSharing
    }

    private func current(_ peer: PeerContext) async -> Bool {
        await server?.isSessionCurrent(fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID) == true
    }

    func status(for peer: PeerContext) -> ScreenShareStatusResponse {
        let access = hasAccessibility
        let recording = hasScreenRecording
        guard permitted(peer) else {
            return .init(
                availability: .disabled, controlAllowed: false, hasAccessibility: access,
                hasScreenRecording: recording)
        }
        guard unlocked else {
            return .init(
                availability: .locked, controlAllowed: false, hasAccessibility: access,
                hasScreenRecording: recording)
        }
        guard grant?.peer.isSameDevice(as: peer) != false else {
            return .init(
                availability: .busy, controlAllowed: false, hasAccessibility: access,
                hasScreenRecording: recording)
        }
        let controlAllowed =
            keepsControl(peer) || allowance.covers(peer)
            || grant.map { $0.once?.survives(hasStreamed: $0.hasStreamed) == true } == true
        // Browser tabs can still be shared without Screen Recording; request() and sources() handle missing access.
        return .init(
            availability: .available,
            canControl: access && (controlAllowed || SystemBrowserDeviceAuthenticator.isAvailable),
            controlAllowed: controlAllowed, hasAccessibility: access, hasScreenRecording: recording)
    }

    func request(_ request: ScreenShareRequest, peer: PeerContext) async -> ScreenShareRequestResponse {
        func denied(_ reason: ScreenShareAvailability) -> ScreenShareRequestResponse {
            .init(requestID: request.requestID, availability: reason)
        }
        guard permitted(peer), !Task.isCancelled else { return denied(.unauthorized) }
        guard unlocked else { return denied(.locked) }
        if let existing = grant {
            // The same device asks again when its connection dropped, which this Mac may not have noticed yet.
            guard existing.peer.isSameDevice(as: peer) else { return denied(.busy) }
            end(.disconnected)
        }
        let pending = Grant(request: request, peer: peer)
        // It is good for asking to control again, once. Anything else asked for gives it up.
        let kept = allowance.take(for: peer)
        if request.mode == .control { pending.once = kept }
        grant = pending
        startWatchdog()
        var refusal: ScreenShareAvailability?
        if await !current(peer) || grant !== pending || Task.isCancelled || !permitted(peer) || !unlocked {
            refusal = .unauthorized
        } else if request.mode == .control {
            // Viewing is already granted persistently via Allow Screen Sharing in Settings > Devices.
            refusal = await self.refusal(ofControlFor: pending)
        }
        if let refusal {
            if grant === pending { end(.hostStopped) }
            return denied(refusal)
        }
        pending.mode = request.mode
        pending.expires = .now + Self.selectionTime
        showStop(for: peer)
        return .init(requestID: request.requestID, availability: .available, grantID: pending.id, mode: request.mode)
    }

    /// Changes whether the viewer controls the stream that is up, which goes on as it is.
    func setMode(_ request: ScreenShareModeRequest, peer: PeerContext) async throws -> ScreenShareMode {
        guard let owner = grant, owner.id == request.grantID, owner.peer.isSameSession(as: peer),
            active?.id == request.takeoverID, await current(peer), grant === owner, permitted(peer), unlocked
        else { throw ScreenShareAvailability.unauthorized }
        switch request.mode {
        case .view:
            dismissConsent()
            (owner.mode, owner.authenticated, owner.persistedControl, owner.once) = (.view, false, false, nil)
            if let active {
                active.input.stopWatchingLocalInput()
                active.input.releaseActiveInputs(on: active.target)
            }
        case .control:
            if owner.mode == .control { break }
            if let refusal = await refusal(ofControlFor: owner) { throw refusal }
            owner.mode = .control
            active?.input.watchLocalInput()
        }
        return request.mode
    }

    private func keepsControl(_ peer: PeerContext) -> Bool {
        bridge.device(fingerprint: peer.publicKeyFingerprint)?.allowsScreenControl == true
    }

    /// Asks whoever is at this Mac to let `owner` control it, unless they already did. Answers why it may not.
    private func refusal(ofControlFor owner: Grant) async -> ScreenShareAvailability? {
        let peer = owner.peer
        // Control requires Accessibility first; trigger the native prompt and guide on this Mac if missing.
        guard hasAccessibility else {
            BrowserPermissionGuide.shared.show(.accessibility)
            return .accessibilityRequired
        }
        if keepsControl(peer) || owner.once != nil {
            (owner.authenticated, owner.persistedControl) = (true, keepsControl(peer))
            return nil
        }
        guard consentSheet == nil, consentContinuation == nil else { return .busy }
        let consent = await askForControlConsent(from: peer)
        guard grant === owner else {
            switch owner.endReason {
            case .timedOut: return .expired
            case .spaceLocked: return .locked
            case .permissionRevoked: return !permitted(peer) ? .disabled : .unauthorized
            default: return .cancelled
            }
        }
        switch consent {
        case .always, .once: break
        case .declined: return .declined
        case .unanswered: return .expired
        }
        if SystemBrowserDeviceAuthenticator.isAvailable {
            guard
                (try? await SystemBrowserDeviceAuthenticator().authenticate(
                    reason: String(localized: "Allow \(peer.peerName) to control this Mac."))) == true
            else { return .authenticationFailed }
        }
        guard await current(peer), grant === owner, unlocked, permitted(peer), !Task.isCancelled else {
            return .unauthorized
        }
        if case .always = consent {
            _ = bridge.setAllowsScreenControl(true, for: peer.peerID)
            owner.persistedControl = true
        } else {
            owner.once = .consented
        }
        owner.authenticated = true
        return nil
    }

    private func askForControlConsent(from peer: PeerContext) async -> Consent {
        let timeout = Task { [weak self] in
            if (try? await Task.sleep(for: Self.consentTime)) != nil { self?.dismissConsent() }
        }
        defer {
            timeout.cancel()
            consentSheet = nil
        }
        return switch await controlConsentResponse(from: peer) {
        case .alertFirstButtonReturn: .always
        case .alertSecondButtonReturn: .once
        case .alertThirdButtonReturn: .declined
        default: .unanswered
        }
    }

    private func dismissConsent() {
        if let sheet = consentSheet?.window { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
        if consentPanel != nil || consentContinuation != nil { finishFloatingConsent(.cancel) }
    }

    private func controlConsentResponse(from peer: PeerContext) async -> NSApplication.ModalResponse {
        NSApp.unhide(nil)
        NSApp.activate()
        NSApp.requestUserAttention(.criticalRequest)
        let normalWindows = application.normalWindowModels().compactMap(\.window)
        if let window = normalWindows.first(where: { $0.isVisible && $0.attachedSheet == nil })
            ?? normalWindows.first(where: { $0.attachedSheet == nil })
        {
            let copy = OhmScreenControlPrompt(peerName: peer.peerName)
            let alert = NSAlert()
            alert.messageText = copy.title
            alert.informativeText = copy.message
            alert.addButton(withTitle: copy.alwaysAllow)
            alert.addButton(withTitle: copy.allowOnce)
            let decline = alert.addButton(withTitle: copy.decline)
            decline.keyEquivalent = "\u{1b}"
            consentSheet = alert
            if !window.isVisible { window.makeKeyAndOrderFront(nil) }
            return await alert.beginSheetModal(for: window)
        }
        // When Ohm has no window open, use a non-blocking floating panel so cancel, lock, revoke and timeout work.
        return await withCheckedContinuation { continuation in
            consentContinuation = continuation
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 186),
                styleMask: [.titled, .nonactivatingPanel],
                backing: .buffered, defer: false)
            panel.title = String(localized: "Screen Control Request")
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let view = OhmScreenControlPromptView(peerName: peer.peerName) { [weak self] response in
                self?.finishFloatingConsent(response)
            }
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            panel.contentView = host
            panel.center()
            consentPanel = panel
            panel.orderFrontRegardless()
        }
    }

    private func finishFloatingConsent(_ response: NSApplication.ModalResponse) {
        let panel = consentPanel
        consentPanel = nil
        panel?.close()
        let continuation = consentContinuation
        consentContinuation = nil
        continuation?.resume(returning: response)
    }

    private func authorized(_ owner: Grant, peer: PeerContext, current: Bool, eligible: Bool) -> Bool {
        let device = bridge.device(fingerprint: peer.publicKeyFingerprint)
        let controlStillAllowed = !owner.persistedControl || device?.allowsScreenControl == true
        return gate.allowsFrame(
            paired: device?.id == peer.peerID,
            approved: (device?.grantedScope ?? .tabsOnly) >= .approve && peer.effectiveScope >= .approve,
            permitted: device?.allowsScreenSharing == true && peer.allowsScreenSharing && controlStillAllowed,
            current: current,
            consent: grant === owner && owner.mode != nil && (active != nil || .now < owner.expires),
            sameOwner: owner.peer.isSameSession(as: peer), eligible: eligible && unlocked)
    }

    // MARK: - Actions - Discovery

    private var spaces: [SpaceModel] {
        OhmLiveStream.unlockedShareableSpaces(in: application.browser.core, spaceAccess: application.spaceAccess)
    }

    private func page(tabID: UUID, spaceID: UUID) -> BrowserPage? {
        guard let space = spaces.first(where: { $0.id == spaceID }),
            let tab = space.tabs.model(tabID)
        else { return nil }
        return page(tab, in: space)
    }

    private func page(_ tab: TabStateModel, in space: SpaceModel) -> BrowserPage? {
        guard tab.placement.isPersons, tab.nativeView == nil, tab.agentID == nil,
            tab.url.flatMap(URL.init(string:))?.webScheme != nil
        else { return nil }
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        for pool in application.pagePoolRegistry.livePools {
            if let page = pool.residentPage(matching: assignment) { return page }
        }
        return nil
    }

    /// Whether a window of Ohm's shows on a shared display. A browser window does unless it is private or its Space is
    /// locked, and so do its popovers and an open menu. Settings, Passwords, and every sheet and panel that asks for
    /// something stay hidden, as does whatever isn't known.
    private func showsOhmWindow(_ window: OhmMacComputerWindow) -> Bool {
        if window.layer == CGWindowLevelForKey(.popUpMenuWindow) { return NSApp.keyWindow.map(isOrdinary) == true }
        return NSApp.window(withWindowNumber: Int(window.id)).map(isOrdinary) == true
    }

    private func isOrdinary(_ window: NSWindow) -> Bool {
        guard window.sheetParent == nil, window.identifier != OhmDesktopShield.hiddenPanel else { return false }
        if let parent = window.parent { return isOrdinary(parent) }
        let coordinator = application.windowCoordinator
        let model = coordinator.openWindowPages.lazy.compactMap { coordinator.existingModel(for: $0.windowID) }
            .first { model in
                // A page that fills the screen does so in a window of its own.
                (model.window ?? model.pages.presentationWindow) === window
                    || model.pages.presentedTabIDs.contains {
                        model.pages.residentPage(ofTab: $0)?.nativeView.window === window
                    }
            }
        guard let model, !model.isTemporary, !model.browser.isPrivateBrowsing, model.pages !== application.privatePages,
            let space = model.browser.shownSpace
        else { return false }
        return !application.spaceAccess.isLocked(space)
    }

    private func refused(_ app: SCRunningApplication) -> Bool {
        BrowserComputerAppProtection(bundleID: app.bundleIdentifier, appName: app.applicationName) == .refused
    }

    private func eligibleWindow(_ window: SCWindow) -> Bool {
        guard let app = window.owningApplication, app.processID != getpid(), !refused(app) else { return false }
        return window.windowLayer == 0 && window.isOnScreen && window.frame.width > 40 && window.frame.height > 40
    }

    private func content() async throws -> SCShareableContent {
        guard hasScreenRecording else { throw ScreenShareAvailability.screenRecordingRequired }
        return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    func sources(_ request: ScreenShareSourcesRequest, peer: PeerContext) async throws -> ScreenShareSourcesResponse {
        guard let owner = grant, owner.id == request.grantID, owner.peer.isSameSession(as: peer), owner.mode != nil,
            !owner.changing
        else { throw ScreenShareAvailability.unauthorized }
        let recordingAllowed = hasScreenRecording
        let content = recordingAllowed ? try? await content() : nil
        guard authorized(owner, peer: peer, current: await current(peer), eligible: true), !owner.changing else {
            throw ScreenShareAvailability.unauthorized
        }
        var handles: [ScreenShareTarget: Handle] = [:]
        var displays: [ScreenShareDisplay] = []
        var windows: [ScreenShareWindow] = []
        var tabs: [ScreenShareTab] = []
        for display in content?.displays ?? [] {
            let id = UUID()
            let number = display.displayID
            let screen = NSScreen.screens.first {
                ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == number
            }
            let mode = CGDisplayCopyDisplayMode(number)
            handles[.display(id)] = .display(number)
            displays.append(
                .init(
                    id: id, name: screen?.localizedName ?? String(localized: "Display"),
                    isBuiltIn: CGDisplayIsBuiltin(number) != 0, isMain: CGDisplayIsMain(number) != 0,
                    pixelWidth: mode?.pixelWidth ?? display.width, pixelHeight: mode?.pixelHeight ?? display.height))
        }
        if hasAccessibility {
            for window in content?.windows ?? [] where eligibleWindow(window) {
                guard let app = window.owningApplication else { continue }
                let id = UUID()
                handles[.window(id)] = .window(window.windowID, app.processID)
                windows.append(
                    .init(
                        id: id, title: window.title ?? app.applicationName,
                        appName: app.applicationName, bundleID: app.bundleIdentifier))
            }
        }
        for space in spaces {
            for tab in space.tabs.models {
                guard page(tab, in: space) != nil,
                    let url = tab.url.flatMap(URL.init(string:))
                else { continue }
                let id = UUID()
                handles[.tab(id)] = .tab(tab.id, space.id)
                let host = application.browser.core.linkToCopy(url, title: tab.displayTitle).url?.host() ?? ""
                tabs.append(.init(id: id, title: tab.displayTitle, siteHost: host, spaceName: space.settings.name))
            }
        }
        if displays.isEmpty && windows.isEmpty && tabs.isEmpty && !recordingAllowed {
            BrowserPermissionGuide.shared.show(.screenRecording)
            throw ScreenShareAvailability.screenRecordingRequired
        }
        let catalog = ScreenShareCatalog(owner: peer, grantID: owner.id, targets: Set(handles.keys))
        owner.catalog = catalog
        owner.handles = handles
        return .init(
            catalogID: catalog.id, displays: displays, windows: windows, tabs: tabs,
            screenRecordingMissing: !recordingAllowed)
    }

    // MARK: - Actions - Selection

    func open(_ request: ScreenShareOpenRequest, peer: PeerContext) async throws -> ScreenShareOpenResponse {
        // An older Ohm knows no reason for this, and shows what it is told instead.
        guard (request.mediaVersion ?? 0) >= MediaWire.version else {
            throw DeviceLinkError.requestFailed("Update Ohm on this device to view this Mac’s screen.")
        }
        guard active == nil else { throw ScreenShareAvailability.busy }
        return try await select(request, peer: peer, replacing: nil)
    }

    func switchSource(_ request: ScreenShareSwitchRequest, peer: PeerContext) async throws -> ScreenShareOpenResponse {
        guard let stream = active, stream.id == request.takeoverID,
            stream.generation == request.geometryGeneration
        else { throw ScreenShareAvailability.staleCatalog }
        let selection = ScreenShareOpenRequest(
            grantID: request.grantID, catalogID: request.catalogID, target: request.target,
            viewportWidth: request.viewportWidth, viewportHeight: request.viewportHeight)
        return try await select(selection, peer: peer, replacing: stream)
    }

    private func select(
        _ request: ScreenShareOpenRequest, peer: PeerContext, replacing previous: Stream?
    ) async throws -> ScreenShareOpenResponse {
        guard let owner = grant, owner.id == request.grantID, owner.peer.isSameSession(as: peer),
            owner.mode != nil, !owner.changing
        else { throw ScreenShareAvailability.unauthorized }
        guard let catalog = owner.catalog, let handle = owner.handles[request.target],
            catalog.allows(
                request.target, peer: peer, grantID: owner.id, catalogID: request.catalogID, sameProcess: true)
        else { throw ScreenShareAvailability.staleCatalog }
        owner.changing = true
        defer { owner.changing = false }
        let oldGeneration = previous?.generation
        let selection = try await resolve(handle)
        let live = await current(peer)
        guard active === previous, previous?.generation == oldGeneration, !Task.isCancelled,
            authorized(owner, peer: peer, current: live, eligible: true), let mode = owner.mode,
            mode == .view || (owner.authenticated && hasAccessibility)
        else { throw ScreenShareAvailability.unauthorized }
        guard
            catalog.allows(
                request.target, peer: peer, grantID: owner.id, catalogID: request.catalogID,
                sameProcess: selection.isSameProcess), selection.isEligible()
        else { throw ScreenShareAvailability.staleCatalog }
        // Releasing the previous hold can immediately evict an overdue tab.
        let capture = OhmTakeoverCapture(
            source: selection.source, maxWidth: CGFloat(request.viewportWidth),
            maxHeight: CGFloat(request.viewportHeight))
        guard capture.isActive else { throw ScreenShareAvailability.targetUnavailable }
        previous?.close()
        let stream = Stream(
            id: previous?.id ?? UUID(), generation: (oldGeneration ?? 0) + 1, selection: selection, capture: capture)
        active = stream
        sessions.begin(stream.id) { [weak self] in self?.end(.sessionReplaced) }
        if mode == .control { stream.input.watchLocalInput() }
        capture.onFailure = { [weak self, weak stream] in
            guard let self, let stream, active === stream else { return }
            end(.hostStopped)
        }
        if let (shield, coverage) = selection.shield { protect(stream, with: shield, covering: coverage) }
        let offer = await stream.live.startMedia(
            for: peer, purpose: .screenShare, requestedMaxFPS: request.maxFPS,
            pictureGuard: selection.shield?.0,
            onClosed: { [weak self, weak stream] in
                Task { @MainActor in
                    guard let self, let stream, self.active === stream else { return }
                    self.end(.disconnected)
                }
            })
        guard active === stream else {
            stream.close()
            throw ScreenShareAvailability.cancelled
        }
        guard let offer else {
            end(.hostStopped)
            throw ScreenShareAvailability.targetUnavailable
        }
        // Immediately halt the video when a shared tab's Space locks.
        if case .tab(_, let spaceID) = handle {
            stream.live.observeAccess(
                allowed: { [weak self, weak stream] in
                    guard let self, let stream, self.active === stream else { return false }
                    return self.spaces.contains { $0.id == spaceID }
                },
                onRevoked: { [weak self, weak stream] in
                    guard let self, let stream, self.active === stream else { return }
                    self.end(.spaceLocked)
                })
        }
        return .init(
            takeoverID: stream.id, geometryGeneration: stream.generation, contentWidth: Int(stream.size.width),
            contentHeight: Int(stream.size.height), title: selection.title, mode: mode, media: offer)
    }

    private func resolve(_ handle: Handle) async throws -> Selection {
        switch handle {
        case .display(let id):
            guard hasScreenRecording else { throw ScreenShareAvailability.screenRecordingRequired }
            let shield = OhmDesktopShield(display: id) { [weak self] in self?.showsOhmWindow($0) == true }
            let (filter, coverage) = try await shield.filter(for: id)
            return Selection(
                target: .display(id), source: .desktop(filter), title: String(localized: "Full Desktop"),
                shield: (shield, coverage), isEligible: { [weak self] in self?.hasScreenRecording == true },
                isPresent: { CGDisplayIsActive(id) != 0 })
        case .window(let id, let pid):
            guard let window = try await content().windows.first(where: { $0.windowID == id }), eligibleWindow(window),
                let app = window.owningApplication, hasAccessibility
            else { throw ScreenShareAvailability.targetUnavailable }
            let native = OhmMacComputerWindow(
                id: id, pid: pid, layer: 0, bounds: window.frame,
                title: window.title, isOnScreen: window.isOnScreen)
            return Selection(
                target: .appWindow(native), source: .appWindow(nil, native),
                title: window.title ?? app.applicationName, isSameProcess: app.processID == pid,
                isEligible: { [weak self] in
                    guard let self else { return false }
                    return hasAccessibility && hasScreenRecording
                        && OhmMacComputerWindow.all(of: pid).contains { $0.id == id && $0.isOnScreen }
                })
        case .tab(let id, let spaceID):
            guard let page = page(tabID: id, spaceID: spaceID) else { throw ScreenShareAvailability.targetUnavailable }
            return Selection(
                target: .browserPage(page), source: .browserPage(page), title: String(localized: "Browser Tab"),
                isEligible: { [weak self] in self?.page(tabID: id, spaceID: spaceID) === page })
        }
    }

    /// Has the picture and the input of a shared display go by what `shield` lets through.
    private func protect(_ stream: Stream, with shield: OhmDesktopShield, covering coverage: OhmDesktopShield.Coverage)
    {
        guard case .display(let display) = stream.target else { return }
        stream.input.desktopGate = { [weak self, weak shield] in
            guard let self, let shield, unlocked else { return .protectedTarget }
            return shield.rejection(of: $0)
        }
        shield.start(
            covering: coverage,
            update: { [weak shield, weak capture = stream.capture] in
                guard let shield, let capture else { throw CancellationError() }
                let next = try await shield.filter(for: display)
                let discards = shield.discardsPictures
                if discards || next.coverage != shield.applied {
                    try await capture.replaceFilter(next.filter, discardingPictures: discards)
                }
                return next.coverage
            },
            retryPicture: { [weak capture = stream.capture] in capture?.retryPicture() })
    }

    // MARK: - Actions - Updates

    func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse {
        let denied = TakeoverUpdateResponse(accepted: false, geometryGeneration: 0)
        guard let owner = grant, owner.peer.isSameSession(as: peer), let stream = active,
            stream.id == request.takeoverID
        else { return denied }
        let live = await current(peer)
        guard active === stream else { return denied }
        guard authorized(owner, peer: peer, current: live, eligible: stream.selection.isEligible()) else {
            end(.permissionRevoked)
            return denied
        }
        stream.live.checkSize()
        guard stream.generation == request.geometryGeneration else {
            if request.events.contains(where: { $0.kind == .keyUp || $0.kind == .pointerUp }) {
                stream.input.releaseActiveInputs(on: stream.target)
            }
            return .rejected(.staleGeometry, geometryGeneration: stream.generation)
        }
        stream.live.lastHeartbeat = .now
        if stream.capture.hasDelivered { owner.hasStreamed = true }
        if let width = request.viewportWidth {
            stream.capture.updateViewport(width: CGFloat(width), height: request.viewportHeight.map(CGFloat.init))
        }
        if request.requestKeyFrame { stream.capture.requestKeyFrame() }
        guard !request.events.isEmpty else { return stream.live.accepted() }
        guard request.events.count <= 128,
            request.events.reduce(0, { $0 + ($1.text?.utf16.count ?? 0) }) <= 4096
        else { return .rejected(.invalidTarget, geometryGeneration: stream.generation) }
        return await stream.live.withSerializedInput {
            let stillLive = await current(peer)
            guard active === stream else { return denied }
            var rejection = inputRejection(owner, on: stream, generation: request.geometryGeneration, live: stillLive)
            if rejection == nil {
                rejection = await stream.input.apply(request.events, to: stream.target) {
                    self.inputRejection(owner, on: stream, generation: request.geometryGeneration, live: stillLive)
                        == nil
                }
                if rejection == .notControlling {
                    rejection =
                        inputRejection(owner, on: stream, generation: request.geometryGeneration, live: stillLive)
                        ?? .notControlling
                }
            }
            guard active === stream else { return denied }
            if let rejection {
                if !stream.selection.isEligible() { end(.permissionRevoked) }
                return .rejected(rejection, geometryGeneration: stream.generation)
            }
            if request.events.contains(where: OhmTakeoverInput.canMoveFocus) { stream.live.focus?.inputMovedFocus() }
            stream.capture.nudge()
            return stream.live.accepted()
        }
    }

    /// Why `owner` may not act on what `stream` shows right now, or nil when it may.
    private func inputRejection(
        _ owner: Grant, on stream: Stream, generation: Int, live: Bool
    ) -> TakeoverInputRejection? {
        stream.live.checkSize()
        let isAllowed = gate.allowsInput(
            authorized: authorized(
                owner, peer: owner.peer, current: live, eligible: stream.selection.isEligible()) && !owner.changing,
            control: owner.mode == .control, authenticated: owner.authenticated && hasAccessibility,
            sameStream: active === stream, sameGeneration: generation == stream.generation)
        if isAllowed { return nil }
        if generation != stream.generation { return .staleGeometry }
        return owner.mode == .control && !hasAccessibility ? .accessibilityMissing : .notControlling
    }

    // MARK: - Actions - Lifetime

    func stop(_ request: ScreenShareStopRequest, peer: PeerContext) -> Bool {
        // The viewer is done, so control given once is used up, even if its video went away first.
        allowance.discard(for: peer.peerID)
        guard grant?.peer.isSameSession(as: peer) == true, active?.id == request.takeoverID else { return false }
        end(.userClosed)
        return true
    }

    func cancel(_ request: ScreenShareCancelRequest, peer: PeerContext) -> Bool {
        allowance.discard(for: peer.peerID)
        guard let grant, grant.peer.isSameSession(as: peer), request.requestID != nil || request.grantID != nil,
            request.requestID == nil || request.requestID == grant.requestID,
            request.grantID == nil || request.grantID == grant.id
        else { return false }
        end(.userClosed)
        return true
    }

    func handleSessionEnded(fingerprint: String, sessionID: UUID, peerID: UUID) {
        guard let peer = grant?.peer, peer.publicKeyFingerprint == fingerprint,
            peer.peerID == peerID, peer.sessionID == sessionID
        else { return }
        end(.disconnected)
    }

    private func showStop(for peer: PeerContext) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = String(localized: "Sharing Screen with \(peer.peerName) · Stop Sharing")
        item.button?.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: nil)
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(stopSharing)
        statusItem = item
    }

    @objc private func stopSharing() { end(.hostStopped) }

    private func observeSession() {
        func observe(_ center: NotificationCenter, _ name: Notification.Name, reason: TakeoverEndReason) {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.end(reason) }
            }
            observers.append((center, observer))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification, reason: .spaceLocked)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, reason: .spaceLocked)
        observe(DistributedNotificationCenter.default(), .init("com.apple.screenIsLocked"), reason: .spaceLocked)
        observe(.default, NSApplication.willTerminateNotification, reason: .hostStopped)
    }

    private func startWatchdog() {
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, let grant else { return }
                guard unlocked && permitted(grant.peer) else { return end(.permissionRevoked) }
                if grant.persistedControl,
                    bridge.device(fingerprint: grant.peer.publicKeyFingerprint)?.allowsScreenControl != true
                {
                    return end(.permissionRevoked)
                }
                if let stream = active {
                    if .now - stream.live.lastHeartbeat >= TakeoverWire.leaseTimeout { return end(.timedOut) }
                    stream.absence = stream.selection.isPresent() ? 0 : stream.absence + 1
                    if !stream.selection.isEligible() || stream.absence >= Self.longestAbsence {
                        return end(.targetClosed)
                    }
                    if grant.mode == .control && !hasAccessibility { return end(.permissionRevoked) }
                } else if .now >= grant.expires {
                    return end(.timedOut)
                }
            }
        }
    }

    /// Ends what is shared or asked for, and with it control given once, unless only the connection dropped.
    func end(_ reason: TakeoverEndReason) {
        let isDropped = reason == .disconnected || reason == .timedOut
        if !isDropped { allowance.discard() }
        guard let owner = grant else { return }
        if isDropped, let once = owner.once, owner.authenticated, owner.mode == .control {
            allowance.shareDropped(
                with: once, hasStreamed: owner.hasStreamed || active?.capture.hasDelivered == true, of: owner.peer)
        }
        owner.endReason = reason
        grant = nil
        let stream = active
        active = nil
        watchdog?.cancel()
        watchdog = nil
        dismissConsent()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        if let stream { sessions.finish(stream.id) }
        stream?.close()
        guard let stream, let server, reason != .disconnected,
            let wire = try? ScreenShareWire.encodeEnded(.init(takeoverID: stream.id, reason: reason))
        else { return }
        let peer = owner.peer
        Task {
            await server.emitUnicastEvent(
                wire, toPeerFingerprint: peer.publicKeyFingerprint,
                sessionID: peer.sessionID, permission: .screenShare)
        }
    }
}

private struct OhmScreenControlPrompt {
    let peerName: String

    var title: String { String(localized: "Allow \(peerName) to control this Mac?") }
    var message: String {
        String(
            localized:
                "This lets \(peerName) use your mouse and keyboard during Screen Sharing. You can turn it off any time in Settings > Devices."
        )
    }
    var alwaysAllow: String { String(localized: "Always Allow") }
    var allowOnce: String { String(localized: "Allow Once") }
    var decline: String { String(localized: "Decline") }
}

private struct OhmScreenControlPromptView: View {
    let peerName: String
    let onResponse: (NSApplication.ModalResponse) -> Void

    var body: some View {
        let copy = OhmScreenControlPrompt(peerName: peerName)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(copy.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(copy.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(copy.decline) { onResponse(.alertThirdButtonReturn) }
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Button(copy.allowOnce) { onResponse(.alertSecondButtonReturn) }
                Button(copy.alwaysAllow) { onResponse(.alertFirstButtonReturn) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380, height: 186)
    }
}
