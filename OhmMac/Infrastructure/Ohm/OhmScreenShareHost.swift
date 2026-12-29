import AppKit
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
@preconcurrency import ScreenCaptureKit
import SwiftUI
import Synchronization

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
        var endReason: TakeoverEndReason?
        var catalog: ScreenShareCatalog?
        var handles: [ScreenShareTarget: Handle] = [:]
        var expires = ContinuousClock.now + .seconds(90)
        var changing = false

        init(request: ScreenShareRequest, peer: PeerContext) {
            requestID = request.requestID
            self.peer = peer
        }
    }

    @MainActor
    final class DesktopProtection {
        struct Snapshot {
            var protectedWindows: [CGWindowID: pid_t] = [:]
            var windows: [(bounds: CGRect, included: Bool)] = []

            mutating func recordOhmWindow(_ id: CGWindowID, bounds: CGRect, layer: Int, protected: Bool?) {
                // Ohm is excluded as a process. Menus and tooltips still block input, but only
                // protected browser windows and unidentified normal windows invalidate capture.
                if protected ?? (layer == 0) { protectedWindows[id] = getpid() }
                windows.append((bounds, false))
            }

            mutating func recordWindow(_ bounds: CGRect, ownerName: String?, hasApplication: Bool, included: Bool) {
                // Window Server draws the cursor and menu bar over the actual accessibility target.
                if !hasApplication && ownerName == "Window Server" { return }
                windows.append((bounds, included))
            }
        }

        let approved: [pid_t: NSRunningApplication]
        private var initial: [CGWindowID: pid_t]?
        private var invalidated = false
        private var windows: [(bounds: CGRect, included: Bool)] = []

        init(approved: [pid_t: NSRunningApplication]) {
            self.approved = approved
        }

        /// A stale filter never becomes usable again, even if the window disappears.
        func accepts(_ snapshot: Snapshot) -> Bool {
            if initial == nil { initial = snapshot.protectedWindows }
            if initial != snapshot.protectedWindows { invalidated = true }
            windows = snapshot.windows
            return !invalidated
        }

        func permits(_ point: CGPoint) -> Bool {
            !invalidated && windows.first { $0.bounds.contains(point) }?.included == true
        }
    }

    @MainActor
    private final class Stream {
        let id: UUID
        let input = OhmTakeoverInput()
        let target: OhmTakeoverInput.Target
        let capture: OhmTakeoverCapture
        let eligible: @MainActor () -> Bool
        var generation: Int
        var credits = TakeoverCreditWindow()
        var heartbeat = ContinuousClock.now
        var size: CGSize
        var applying = false
        var applyWaiters: [CheckedContinuation<Void, Never>] = []
        var desktop: DesktopProtection?
        let fastState = OhmTakeoverCapture.FastMediaState()
        var usesQUIC = false
        var safetyTask: Task<Void, Never>?
        private(set) var focus: OhmTakeoverFocus?

        init(
            id: UUID, generation: Int, target: OhmTakeoverInput.Target, capture: OhmTakeoverCapture,
            eligible: @escaping @MainActor () -> Bool
        ) {
            self.id = id
            self.generation = generation
            self.target = target
            self.capture = capture
            self.eligible = eligible
            size = Self.contentSize(target)
            fastState.setGeneration(generation)
            guard case .browserPage(let page) = target else { return }
            let focus = OhmTakeoverFocus(
                document: { page.committedNavigationCount },
                look: { [input] in await input.focusedField(on: .browserPage(page)) })
            focus.onChange = { [weak self, weak capture] in
                guard let self else { return }
                self.fastState.setFocused(self.focus?.current != nil)
                capture?.requestKeyFrame()
            }
            self.focus = focus
        }

        static func contentSize(_ target: OhmTakeoverInput.Target) -> CGSize {
            switch target {
            case .display(let display): return CGDisplayBounds(display).size
            case .appWindow(let window): return window.boundsNow.size
            case .device(let device): return device.size
            case .browserPage(let page):
                let size = page.viewportSize
                return size.width > 0 && size.height > 0 ? size : CGSize(width: 1280, height: 800)
            }
        }

        var currentSiteHost: String? {
            guard case .browserPage(let page) = target else { return nil }
            return page.live.documentURL?.host()
        }

        var currentSiteOrigin: String? {
            guard case .browserPage(let page) = target else { return nil }
            return page.live.documentURL.flatMap(CredentialOrigin.init(url:))?.description
        }

        var supportsCredentialFill: Bool {
            if case .browserPage = target { return true }
            return false
        }

        func accepted() -> TakeoverUpdateResponse {
            let field = focus?.current
            let blocked = input.isSecureInputBlocked(on: target)
            return TakeoverUpdateResponse(
                accepted: true, geometryGeneration: generation, textInputFocused: field != nil,
                textInputPoint: field?.point, textInputRect: field?.rect, textInputKind: field?.kind,
                textInputHasUsername: field?.hasUsername, textInputHasPassword: field?.hasPassword,
                textInputBlocked: blocked ? true : nil, siteHost: currentSiteHost, siteOrigin: currentSiteOrigin,
                supportsCredentialFill: supportsCredentialFill ? true : nil)
        }

        func checkSize() {
            let current = Self.contentSize(target)
            guard size != current else { return }
            size = current
            generation += 1
            fastState.setGeneration(generation)
            capture.requestKeyFrame()
        }

        func close() {
            fastState.revoke()
            safetyTask?.cancel()
            safetyTask = nil
            if usesQUIC { MediaQUICHost.shared.closeSession() }
            focus?.stop()
            input.releaseHeldInputs(on: target)
            capture.stop()
            let waiters = applyWaiters
            applyWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
    }

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let bridge: OhmDeviceLinkBridge
    private let gate = LinkedScreenShareGate()
    private weak var server: DeviceLinkHostServer?
    private var grant: Grant?
    private var active: Stream?
    private var statusItem: NSStatusItem?
    private var consentSheet: NSAlert?
    private var consentPanel: NSPanel?
    private var consentContinuation: CheckedContinuation<NSApplication.ModalResponse, Never>?
    private var watchdog: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    // MARK: - Initializers

    init(application: BrowserMacApplication, bridge: OhmDeviceLinkBridge) {
        self.application = application
        self.bridge = bridge
        super.init()
        bridge.screenSharingChanged = { [weak self] id, allowed in
            guard let self, !allowed, grant?.peer.peerID == id else { return }
            end(.permissionRevoked)
        }
        bridge.screenControlChanged = { [weak self] id, allowed in
            guard let self, !allowed, let grant, grant.peer.peerID == id, grant.mode == .control
            else { return }
            end(.permissionRevoked)
        }
    }

    // MARK: - Actions - Consent

    func attach(server: DeviceLinkHostServer) -> ScreenShareLinkCapability {
        self.server = server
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
        guard grant == nil || grant?.peer.ownsScreenShare(peer) == true else {
            return .init(
                availability: .busy, controlAllowed: false, hasAccessibility: access,
                hasScreenRecording: recording)
        }
        let device = bridge.device(fingerprint: peer.publicKeyFingerprint)
        let controlAllowed = device?.allowsScreenControl == true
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
            guard existing.peer.ownsScreenShare(peer) else { return denied(.busy) }
            end(.hostStopped)
        }
        let pending = Grant(request: request, peer: peer)
        grant = pending
        observeSession()
        func reject(_ reason: ScreenShareAvailability) -> ScreenShareRequestResponse {
            if grant === pending { end(.hostStopped) }
            return denied(reason)
        }
        guard await current(peer), grant === pending, !Task.isCancelled, permitted(peer), unlocked else {
            return reject(.unauthorized)
        }
        // Viewing is already granted persistently via Allow Screen Sharing in Settings > Devices.
        if request.mode == .view {
            pending.mode = .view
            pending.expires = .now + .seconds(90)
            showStop(for: peer)
            return .init(requestID: request.requestID, availability: .available, grantID: pending.id, mode: .view)
        }
        // Control requires Accessibility first; trigger the native prompt and guide on this Mac if missing.
        guard hasAccessibility else {
            BrowserPermissionGuide.shared.show(.accessibility)
            return reject(.accessibilityRequired)
        }
        if bridge.device(fingerprint: peer.publicKeyFingerprint)?.allowsScreenControl == true {
            pending.authenticated = true
            pending.persistedControl = true
            pending.mode = .control
            pending.expires = .now + .seconds(90)
            showStop(for: peer)
            return .init(requestID: request.requestID, availability: .available, grantID: pending.id, mode: .control)
        }
        let response = await askForControlConsent(from: peer)
        guard grant === pending else {
            switch pending.endReason {
            case .timedOut: return denied(.expired)
            case .spaceLocked: return denied(.locked)
            case .permissionRevoked:
                return denied(!permitted(peer) ? .disabled : !hasAccessibility ? .accessibilityRequired : .unauthorized)
            default: return denied(.cancelled)
            }
        }
        consentSheet = nil
        guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else {
            return reject(.declined)
        }
        guard hasAccessibility else {
            BrowserPermissionGuide.shared.show(.accessibility)
            return reject(.accessibilityRequired)
        }
        if SystemBrowserDeviceAuthenticator.isAvailable {
            guard
                (try? await SystemBrowserDeviceAuthenticator().authenticate(
                    reason: String(localized: "Allow \(peer.peerName) to control this Mac."))) == true
            else { return reject(.authenticationFailed) }
        }
        guard await current(peer), grant === pending, unlocked, permitted(peer), !Task.isCancelled else {
            return reject(.unauthorized)
        }
        if response == .alertFirstButtonReturn {
            _ = bridge.setAllowsScreenControl(true, for: peer.peerID)
            pending.persistedControl = true
        }
        pending.authenticated = true
        pending.mode = .control
        pending.expires = .now + .seconds(90)
        showStop(for: peer)
        return .init(requestID: request.requestID, availability: .available, grantID: pending.id, mode: .control)
    }

    private func askForControlConsent(from peer: PeerContext) async -> NSApplication.ModalResponse {
        NSApp.unhide(nil)
        NSApp.activate()
        NSApp.requestUserAttention(.criticalRequest)
        let normalWindows = application.normalWindowModels().compactMap(\.window)
        if let window = normalWindows.first(where: { $0.isVisible && $0.attachedSheet == nil })
            ?? normalWindows.first(where: { $0.attachedSheet == nil })
        {
            let alert = NSAlert()
            alert.messageText = String(localized: "Allow \(peer.peerName) to control this Mac?")
            alert.informativeText = String(
                localized:
                    "This lets \(peer.peerName) use your mouse and keyboard during Screen Sharing. You can turn it off any time in Settings > Devices."
            )
            alert.addButton(withTitle: String(localized: "Always Allow"))
            alert.addButton(withTitle: String(localized: "Allow Once"))
            let decline = alert.addButton(withTitle: String(localized: "Decline"))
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

    static func makeConsentPromptView(
        peerName: String, onResponse: @escaping (NSApplication.ModalResponse) -> Void = { _ in }
    ) -> some View {
        OhmScreenControlPromptView(peerName: peerName, onResponse: onResponse)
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
            sameOwner: owner.peer.ownsScreenShare(peer), eligible: eligible && unlocked)
    }

    // MARK: - Actions - Discovery

    private var spaces: [SpaceModel] {
        application.browser.core.state.workspaces.values
            .filter { $0.kind.keepsAppPreferences && !$0.kind.isPrivate }
            .flatMap(\.spaces.models).filter { !application.spaceAccess.isLocked($0) }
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

    private func ohmWindowProtection() -> [CGWindowID: Bool] {
        var protected: [CGWindowID: Bool] = [:]
        for pool in [application.privatePages] + application.windowCoordinator.openWindowPages {
            let model = application.windowCoordinator.existingModel(for: pool.windowID)
            guard let window = model?.window ?? pool.presentationWindow,
                let id = CGWindowID(exactly: window.windowNumber)
            else { continue }
            guard pool !== application.privatePages, let model, !model.isTemporary, !model.browser.isPrivateBrowsing,
                let space = model.browser.shownSpace
            else {
                protected[id] = true
                continue
            }
            protected[id] = application.spaceAccess.isLocked(space)
        }
        return protected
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
        guard let owner = grant, owner.id == request.grantID, owner.peer.ownsScreenShare(peer), owner.mode != nil,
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
        guard active == nil else { throw ScreenShareAvailability.busy }
        return try await select(request, peer: peer, replacing: nil)
    }

    func switchSource(_ request: ScreenShareSwitchRequest, peer: PeerContext) async throws -> ScreenShareOpenResponse {
        guard let stream = active, stream.id == request.takeoverID,
            stream.generation == request.geometryGeneration
        else { throw ScreenShareAvailability.staleCatalog }
        if request.relinquishControl == true {
            guard let owner = grant, owner.id == request.grantID, owner.peer.ownsScreenShare(peer),
                await current(peer), active === stream, grant === owner, !owner.changing, !stream.applying
            else { throw ScreenShareAvailability.unauthorized }
            guard permitted(peer), unlocked, stream.eligible() else {
                end(.permissionRevoked)
                throw ScreenShareAvailability.unauthorized
            }
            owner.mode = .view
            owner.authenticated = false
            owner.persistedControl = false
            stream.input.releaseHeldInputs(on: stream.target)
            return .init(
                takeoverID: stream.id, geometryGeneration: stream.generation, contentWidth: Int(stream.size.width),
                contentHeight: Int(stream.size.height), title: "", mode: .view)
        }
        let selection = ScreenShareOpenRequest(
            grantID: request.grantID, catalogID: request.catalogID, target: request.target,
            viewportWidth: request.viewportWidth, viewportHeight: request.viewportHeight)
        return try await select(selection, peer: peer, replacing: stream)
    }

    private func select(
        _ request: ScreenShareOpenRequest, peer: PeerContext, replacing previous: Stream?
    ) async throws -> ScreenShareOpenResponse {
        guard let owner = grant, owner.id == request.grantID, owner.peer.ownsScreenShare(peer),
            let mode = owner.mode, !owner.changing
        else { throw ScreenShareAvailability.unauthorized }
        guard let catalog = owner.catalog, let handle = owner.handles[request.target],
            catalog.allows(
                request.target, peer: peer, grantID: owner.id, catalogID: request.catalogID, sameProcess: true)
        else { throw ScreenShareAvailability.staleCatalog }
        owner.changing = true
        defer { owner.changing = false }
        let oldGeneration = previous?.generation
        let content: SCShareableContent?
        if case .tab = handle { content = nil } else { content = try await self.content() }
        let live = await current(peer)
        guard active === previous, previous?.generation == oldGeneration, !Task.isCancelled,
            authorized(owner, peer: peer, current: live, eligible: true),
            mode == .view || (owner.authenticated && hasAccessibility)
        else {
            throw ScreenShareAvailability.unauthorized
        }
        let target: OhmTakeoverInput.Target
        let source: OhmTakeoverCapture.Source
        let eligible: @MainActor () -> Bool
        let title: String
        var sameProcess = true
        var desktop: DesktopProtection?
        switch handle {
        case .display(let id):
            guard let content, let display = content.displays.first(where: { $0.displayID == id }) else {
                throw ScreenShareAvailability.targetUnavailable
            }
            // Including approved processes also excludes apps that launch and disappear between
            // two Window Server snapshots. No Ohm window can opt back in, even on another layer.
            var approved: [pid_t: NSRunningApplication] = [:]
            let included = content.applications.filter { candidate in
                let pid = candidate.processID
                guard pid != getpid(), !refused(candidate),
                    let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                    BrowserComputerAppProtection(bundleID: app.bundleIdentifier, appName: app.localizedName) != .refused
                else { return false }
                approved[pid] = app
                return true
            }
            guard !included.isEmpty else { throw ScreenShareAvailability.targetUnavailable }
            let protection = DesktopProtection(approved: approved)
            desktop = protection
            let bounds = CGDisplayBounds(id)
            target = .display(id)
            source = .desktop(SCContentFilter(display: display, including: included, exceptingWindows: []))
            title = String(localized: "Full Desktop")
            eligible = { [weak self] in
                guard let self, CGDisplayIsActive(id) != 0, CGDisplayBounds(id) == bounds,
                    hasScreenRecording
                else { return false }
                return desktopSafe(protection)
            }
        case .window(let id, let pid):
            guard let window = content?.windows.first(where: { $0.windowID == id }), eligibleWindow(window),
                let app = window.owningApplication, hasAccessibility
            else {
                throw ScreenShareAvailability.targetUnavailable
            }
            sameProcess = app.processID == pid
            let native = OhmMacComputerWindow(
                id: id, pid: pid, layer: 0, bounds: window.frame,
                title: window.title, isOnScreen: window.isOnScreen)
            target = .appWindow(native)
            source = .appWindow(nil, native)
            title = window.title ?? app.applicationName
            eligible = { [weak self] in
                guard let self else { return false }
                return hasAccessibility && hasScreenRecording
                    && OhmMacComputerWindow.all(of: pid).contains { $0.id == id && $0.isOnScreen }
            }
        case .tab(let id, let spaceID):
            guard let page = page(tabID: id, spaceID: spaceID) else { throw ScreenShareAvailability.targetUnavailable }
            target = .browserPage(page)
            source = .browserPage(page)
            title = String(localized: "Browser Tab")
            eligible = { [weak self] in self?.page(tabID: id, spaceID: spaceID) === page }
        }
        guard
            catalog.allows(
                request.target, peer: peer, grantID: owner.id, catalogID: request.catalogID,
                sameProcess: sameProcess), eligible()
        else { throw ScreenShareAvailability.staleCatalog }
        // Releasing the previous hold can immediately evict an overdue tab.
        let capture = OhmTakeoverCapture(
            source: source, maxWidth: CGFloat(request.viewportWidth), maxHeight: CGFloat(request.viewportHeight),
            prefersH264: true)
        guard capture.isActive else { throw ScreenShareAvailability.targetUnavailable }
        previous?.close()
        let stream = Stream(
            id: previous?.id ?? UUID(), generation: (oldGeneration ?? 0) + 1, target: target,
            capture: capture, eligible: eligible)
        active = stream
        stream.desktop = desktop
        if case .display(let display) = target, let desktop, mode == .control {
            stream.input.permitsDesktopEvent = { [weak self, weak stream] event, destination in
                guard let self, let stream, unlocked, stream.eligible() else { return false }
                return permitsDesktopInput(
                    event, destination: destination, display: display, protection: desktop,
                    lastPoint: stream.input.lastPointerPoint)
            }
            stream.input.watchLocalInput()
        }
        capture.onFailure = { [weak self, weak stream] in
            guard let self, let stream, active === stream else { return }
            end(.hostStopped)
        }
        let mediaOffer: MediaSessionOffer?
        if (request.mediaVersion ?? 0) >= MediaWire.version,
            let offer = await capture.startMediaSession(
                requestedMaxFPS: request.maxFPS, fastState: stream.fastState,
                onClosed: { [weak self, weak stream] in
                    Task { @MainActor in
                        guard let self, let stream, self.active === stream, stream.usesQUIC else { return }
                        self.end(.disconnected)
                    }
                })
        {
            stream.usesQUIC = true
            mediaOffer = offer
            if stream.desktop != nil {
                stream.safetyTask = Task { [weak self, weak stream] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(200))
                        guard let self, let stream, self.active === stream else { return }
                        if !unlocked || !stream.eligible() {
                            stream.fastState.revoke()
                            MediaQUICHost.shared.closeSession()
                            self.end(.permissionRevoked)
                            return
                        }
                    }
                }
            }
        } else {
            mediaOffer = nil
            capture.start(
                hasCredit: { [weak self, weak stream] in
                    guard let self, let stream, active === stream else { return false }
                    if stream.desktop != nil && (!unlocked || !stream.eligible()) {
                        end(.permissionRevoked)
                        return false
                    }
                    return stream.credits.hasCredit
                },
                onFrame: {
                    [weak self, weak stream, weak owner] frame, _ in
                    guard let self, let stream, let owner else { return false }
                    return await emit(frame, stream: stream, owner: owner)
                })
        }
        return .init(
            takeoverID: stream.id, geometryGeneration: stream.generation, contentWidth: Int(stream.size.width),
            contentHeight: Int(stream.size.height), title: title, mode: mode, media: mediaOffer)
    }

    /// Inspect every layer. Quartz input can reach a window even when the compositor omitted it.
    private func desktopSafe(_ protection: DesktopProtection) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return false }
        var snapshot = DesktopProtection.Snapshot()
        let ohmWindows = ohmWindowProtection()
        var owners: [pid_t: (hasApplication: Bool, refused: Bool)] = [:]
        snapshot.windows.reserveCapacity(windows.count)
        for info in windows {
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            if pid == getpid() {
                guard protection.approved[pid] == nil else { return false }
                snapshot.recordOhmWindow(
                    id, bounds: rect, layer: info[kCGWindowLayer as String] as? Int ?? 0, protected: ohmWindows[id])
                continue
            }
            let ownerName = info[kCGWindowOwnerName as String] as? String
            if owners[pid] == nil {
                let app = protection.approved[pid] ?? NSRunningApplication(processIdentifier: pid)
                let refused =
                    app?.isTerminated == true
                    || BrowserComputerAppProtection(
                        bundleID: app?.bundleIdentifier, appName: app?.localizedName ?? ownerName) == .refused
                owners[pid] = (app != nil, refused)
            }
            guard let owner = owners[pid] else { return false }
            if owner.refused {
                guard protection.approved[pid] == nil else { return false }
                snapshot.protectedWindows[id] = pid
            }
            snapshot.recordWindow(
                rect, ownerName: ownerName, hasApplication: owner.hasApplication,
                included: protection.approved[pid] != nil)
        }
        return protection.accepts(snapshot)
    }

    private func permitsDesktopInput(
        _ event: TakeoverInputEvent, destination: NSRunningApplication?, display: CGDirectDisplayID,
        protection: DesktopProtection, lastPoint: CGPoint
    ) -> Bool {
        switch event.kind {
        case .keyDown, .keyUp, .text:
            guard let app = destination, protection.approved[app.processIdentifier] == app, !app.isTerminated
            else { return false }
            return BrowserComputerAppProtection(bundleID: app.bundleIdentifier, appName: app.localizedName) != .refused
        case .pointerMove, .pointerDown, .pointerUp, .scroll:
            let bounds = CGDisplayBounds(display)
            let point = event.displayPoint(in: bounds) ?? lastPoint
            // A floating window may pass clicks through its visible bounds. Check the actual
            // accessibility hit as well as the frontmost Window Server rectangle.
            var hit: AXUIElement?
            var pid: pid_t = 0
            guard bounds.contains(point), protection.permits(point),
                AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
                    == .success,
                let hit, AXUIElementGetPid(hit, &pid) == .success
            else { return false }
            return protection.approved[pid]?.isTerminated == false
        }
    }

    // MARK: - Actions - Delivery

    private func emit(_ frame: OhmTakeoverEncoder.EncodedFrame, stream: Stream, owner: Grant) async -> Bool {
        let peer = owner.peer
        let live = await current(peer)
        guard active === stream, stream.capture.isActive, let server else { return false }
        guard authorized(owner, peer: peer, current: live, eligible: stream.eligible()) else {
            end(.permissionRevoked)
            return false
        }
        stream.checkSize()
        guard stream.capture.frameIsCurrent else { return false }
        guard let sequence = stream.credits.consumeCredit(isKeyFrame: frame.isKeyFrame) else { return false }
        let event = TakeoverFrameEvent(
            takeoverID: stream.id, sequence: sequence, geometryGeneration: stream.generation,
            encoding: frame.encoding, isKeyFrame: frame.isKeyFrame, width: frame.width, height: frame.height,
            sps: frame.sps, pps: frame.pps, payload: frame.payload,
            textInputFocused: stream.focus?.current != nil)
        guard let wire = try? ScreenShareWire.encodeFrame(event),
            await server.emitUnicastEvent(
                wire, toPeerFingerprint: peer.publicKeyFingerprint,
                sessionID: peer.sessionID, permission: .screenShare)
        else {
            if active === stream { end(.disconnected) }
            return false
        }
        return true
    }

    func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse {
        let denied = TakeoverUpdateResponse(accepted: false, geometryGeneration: 0)
        guard let owner = grant, owner.peer.ownsScreenShare(peer), let stream = active,
            stream.id == request.takeoverID
        else { return denied }
        let live = await current(peer)
        guard active === stream else { return denied }
        guard authorized(owner, peer: peer, current: live, eligible: stream.eligible()) else {
            end(.permissionRevoked)
            return denied
        }
        stream.checkSize()
        guard stream.generation == request.geometryGeneration else {
            if request.events.contains(where: { $0.kind == .keyUp || $0.kind == .pointerUp }) {
                stream.input.releaseActiveInputs(on: stream.target)
            }
            return .init(accepted: false, geometryGeneration: stream.generation, rejectedStaleGeometry: true)
        }
        stream.heartbeat = .now
        if let ack = request.ackedFrameSequence, ack <= stream.credits.lastSentSequence {
            let blocked = !stream.credits.hasCredit
            stream.credits.acknowledge(ack)
            if blocked && stream.credits.hasCredit { stream.capture.creditAvailable() }
        }
        if let width = request.viewportWidth {
            stream.capture.updateViewport(width: CGFloat(width), height: request.viewportHeight.map(CGFloat.init))
        }
        if request.requestKeyFrame { stream.capture.requestKeyFrame() }
        if !request.events.isEmpty {
            guard request.events.count <= 128,
                request.events.reduce(0, { $0 + ($1.text?.utf16.count ?? 0) }) <= 4096,
                !owner.changing,
                gate.allowsInput(
                    authorized: live, control: owner.mode == .control,
                    authenticated: owner.authenticated && hasAccessibility, sameStream: active === stream,
                    sameGeneration: request.geometryGeneration == stream.generation)
            else {
                return .init(accepted: false, geometryGeneration: stream.generation)
            }
            // Serialize concurrent input batches strictly in arrival order (baton passing) instead of dropping events.
            if stream.applying {
                await withCheckedContinuation { stream.applyWaiters.append($0) }
            } else {
                stream.applying = true
            }
            defer {
                if !stream.applyWaiters.isEmpty {
                    stream.applyWaiters.removeFirst().resume()
                } else {
                    stream.applying = false
                }
            }
            let stillLive = await current(peer)
            guard active === stream, !owner.changing,
                authorized(owner, peer: peer, current: stillLive, eligible: stream.eligible()),
                gate.allowsInput(
                    authorized: stillLive, control: owner.mode == .control,
                    authenticated: owner.authenticated && hasAccessibility, sameStream: active === stream,
                    sameGeneration: request.geometryGeneration == stream.generation)
            else {
                return .init(accepted: false, geometryGeneration: stream.generation)
            }
            let applied = await stream.input.apply(request.events, to: stream.target) {
                stream.checkSize()
                guard self.active === stream, !owner.changing, owner.mode == .control,
                    owner.authenticated, self.hasAccessibility, stream.generation == request.geometryGeneration
                else { return false }
                return self.unlocked && self.permitted(peer) && (stream.desktop != nil || stream.eligible())
            }
            guard applied else {
                if active === stream, !stream.eligible() { end(.permissionRevoked) }
                stream.input.releaseActiveInputs(on: stream.target)
                return .init(
                    accepted: false, geometryGeneration: stream.generation,
                    rejectedStaleGeometry: stream.generation != request.geometryGeneration)
            }
            if request.events.contains(where: OhmTakeoverInput.canMoveFocus) { stream.focus?.inputMovedFocus() }
            stream.capture.nudge()
        }
        return active === stream
            ? stream.accepted()
            : .init(accepted: false, geometryGeneration: stream.generation)
    }

    // MARK: - Actions - Lifetime

    func stop(_ request: ScreenShareStopRequest, peer: PeerContext) -> Bool {
        guard grant?.peer.ownsScreenShare(peer) == true, active?.id == request.takeoverID else { return false }
        end(.userClosed)
        return true
    }

    func cancel(_ request: ScreenShareCancelRequest, peer: PeerContext) -> Bool {
        guard let grant, grant.peer.ownsScreenShare(peer), request.requestID != nil || request.grantID != nil,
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
                    if .now - stream.heartbeat >= TakeoverWire.leaseTimeout { return end(.timedOut) }
                    if !stream.eligible() { return end(.targetClosed) }
                    if grant.mode == .control && !hasAccessibility { return end(.permissionRevoked) }
                } else if .now >= grant.expires {
                    return end(.timedOut)
                }
            }
        }
    }

    func end(_ reason: TakeoverEndReason) {
        guard let owner = grant else { return }
        owner.endReason = reason
        grant = nil
        let stream = active
        active = nil
        watchdog?.cancel()
        watchdog = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        if let sheet = consentSheet?.window { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
        consentSheet = nil
        if consentPanel != nil || consentContinuation != nil { finishFloatingConsent(.cancel) }
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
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

private struct OhmScreenControlPromptView: View {
    let peerName: String
    let onResponse: (NSApplication.ModalResponse) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Allow \(peerName) to control this Mac?")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(
                    "This lets \(peerName) use your mouse and keyboard during Screen Sharing. You can turn it off any time in Settings > Devices."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Decline") { onResponse(.alertThirdButtonReturn) }
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 0)
                Button("Allow Once") { onResponse(.alertSecondButtonReturn) }
                Button("Always Allow") { onResponse(.alertFirstButtonReturn) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380, height: 186)
    }
}
