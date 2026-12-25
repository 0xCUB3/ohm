import Darwin
import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Synchronization

/// Headless Swift daemon (`ohmd`) for Ohm native multi-Mac support.
/// Hosts `DeviceLinkHostServer` (Bonjour LAN) using the same Keychain identity and `paired.json`
/// store as `Ohm.app`, spawns on-demand CLI harnesses (`claude`, `codex`, `acp`) in the person's own
/// permission mode only while a turn is active (~12 MB idle RSS), and bridges live tab requests to `Ohm.app`
/// via `OhmSocketClient` when Ohm is running.
@main
struct OhmDaemonMain {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            print(
                """
                ohmd — Ohm Browser Headless Multi-Mac Daemon

                USAGE:
                  ohmd [--pair] [--name <host-name>]

                OPTIONS:
                  --pair                Start a pairing ceremony and print an invite link
                  --name <host-name>    Override the advertised Mac name (defaults to local hostname)
                """)
            return
        }

        let printInvite = args.contains("--pair") || args.contains("--print-invite")
        let hostNameOverride = args.firstIndex(of: "--name").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        let serviceManager = OhmServiceManager()

        // Refuse to clobber an already-running `ohmd`. If `--pair` was requested, ask the live daemon
        // to start a pairing ceremony over its local `0600` control socket instead.
        if let liveStatus = try? serviceManager.callControl(["action": "status"], timeoutSeconds: 2),
            liveStatus["ok"] as? Bool == true
        {
            guard printInvite else {
                log("already running\((liveStatus["pid"] as? Int).map { " (PID \($0))" } ?? "").")
                return
            }
            do {
                let reply = try serviceManager.callControl(["action": "pair"], timeoutSeconds: 5)
                if reply["ok"] as? Bool == true {
                    printInviteURL(reply["url"] as? String)
                    return
                }
                log("pairing failed: \(reply["error"] as? String ?? "unknown error")")
            } catch {
                log("pairing request failed: \(error.localizedDescription)")
            }
            exit(1)
        }

        let state = OhmDaemonState(hostNameOverride: hostNameOverride)
        let identity = await state.loadOrCreateIdentity()
        let server = DeviceLinkHostServer(
            identity: identity,
            transport: LANLinkTransport(identity: identity),
            lookupPeer: { fingerprint in await state.device(fingerprint: fingerprint) },
            onPeerPaired: { device in await state.remember(device) }
        )

        let providerSettings = LocalProviderSettingsService()
        let titles = ChatTitleWriter(settings: providerSettings)
        let memoryPressure = DaemonMemoryPressure()
        memoryPressure.start()
        let runner = HeadlessAgentRunner(server: server, providerSettings: providerSettings)

        await server.register(
            TabsLinkCapability(
                fetchShareableTabs: { Self.fetchLiveAppTabs() },
                onReceiveSharedTab: { request, _ in Self.openLiveAppTab(urlString: request.urlString) }))

        await server.register(
            AgentRelayCapability(
                onListChatSessions: {
                    var list = RemoteChatList(await runner.listSessions())
                    list.hostLoad = await runner.currentHostLoad(memoryPressure: memoryPressure.current)
                    return list
                },
                onFetchChatSession: { await runner.fetchSession($0) },
                onSendChatMessage: { request, _ in await runner.send(request) },
                onStopChatSession: { id, turnID, _ in await runner.stop(id, turnID: turnID) },
                onProvideRoutes: {
                    let port = await server.waitUntilListeningPortReady(timeout: .seconds(1))
                    return await TailscaleRouteDetector.buildHostRoutes(serviceName: identity.name, port: port)
                },
                onFetchProviderSettings: { forceRefresh in
                    let snapshot = await Task.detached(priority: .userInitiated) {
                        providerSettings.latestSnapshot(forceRefresh: forceRefresh).redactedForRemote()
                    }.value
                    return snapshot.with(
                        hostLoad: await runner.currentHostLoad(memoryPressure: memoryPressure.current))
                },
                onUpdateProviderSettings: { patch, _ in
                    let localOnlyFields = patch.localOnlyRemoteFields
                    guard localOnlyFields.isEmpty else {
                        log("rejected remote update to local-only fields: \(localOnlyFields.joined(separator: ", "))")
                        return nil
                    }
                    guard patch == patch.withoutPermissions else {
                        log("rejected remote update to permissions, which need Ohm open to allow")
                        return nil
                    }
                    do {
                        let updated = try await Task.detached(priority: .userInitiated) {
                            try providerSettings.applyOrThrow(patch)
                        }.value
                        if let providerID = patch.providerID, patch.affectsRuntime {
                            ProviderAuthController.recordCredentialChange(for: providerID)
                            await runner.invalidateProvider(providerID)
                        }
                        return updated.redactedForRemote()
                    } catch {
                        log("failed to persist provider settings: \(error.localizedDescription)")
                        return nil
                    }
                },
                onWriteTitle: { await titles.title(for: $0) },
                onRunRemoteAsk: { request, _ in await runner.runOneShot(request) }
            )
        )

        await server.register(ApprovalsLinkCapability { decision, _ in await runner.answerApproval(decision) })
        await server.startHosting()

        let pairedWatcher = PairedDevicesWatcher(directoryURL: state.deviceLinkDir, fileURL: state.pairedURL) {
            Task { await server.refreshPeers() }
        }
        pairedWatcher.start()

        let controlServer = DaemonLocalControl(state: state, identity: identity, server: server)
            .makeSocket(at: serviceManager.controlSocketURL)
        do {
            try controlServer.start()
        } catch {
            log("failed to bind local control socket: \(error.localizedDescription)")
            await server.stopHosting()
            exit(1)
        }

        log("hosting '\(identity.name)' (fp: \(identity.shortFingerprint))")

        if printInvite {
            let port = await server.waitUntilListeningPortReady(timeout: .seconds(2))
            let routes = await TailscaleRouteDetector.buildHostRoutes(serviceName: identity.name, port: port)
            printInviteURL(await server.startPairingCeremony(routes: routes).toUniversalURL()?.absoluteString)
        }

        await waitForShutdownSignal()
        memoryPressure.stop()
        pairedWatcher.stop()
        controlServer.stop()
        await runner.shutdown()
        await server.stopHosting()
        SubprocessLifecycle.terminateAllTrackedProcessGroupsSynchronously()
    }

    static func log(_ message: String) { fputs("ohmd: \(message)\n", stderr) }

    private static func printInviteURL(_ url: String?) {
        if let url { print("Invite link:  \(url)") }
        fflush(stdout)
    }

    /// Retain signal sources for the daemon's lifetime so SIGTERM / SIGINT shut down cleanly.
    private static func waitForShutdownSignal() async {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let sources = [SIGTERM, SIGINT].map { DispatchSource.makeSignalSource(signal: $0, queue: .global()) }
        let resumed = Mutex(false)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let trigger: @Sendable () -> Void = {
                let first = resumed.withLock { flag in
                    defer { flag = true }
                    return !flag
                }
                if first { continuation.resume() }
            }
            for source in sources {
                source.setEventHandler(handler: trigger)
                source.resume()
            }
        }
        for source in sources { source.cancel() }
    }

    // MARK: - Live Ohm.app Bridge

    static func currentPermissions() -> AgentPermissions {
        let defaults = UserDefaults(suiteName: "app.ohm.browser") ?? .standard
        return AgentPermissions(
            mode: defaults.string(forKey: "ohm.ask.trustDial").flatMap(TrustDialMode.init(rawValue:)) ?? .ask)
    }

    private struct DaemonLiveTabSummary: Decodable {
        let id: UUID
        let spaceName: String?
        let title: String
        let copiedURLString: String?
        let isPrivate: Bool
        let isActive: Bool
    }

    private static func isHTTPURL(_ string: String) -> URL? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    private static func fetchLiveAppTabs() -> [ShareableTab] {
        guard let json = try? OhmSocketClient(timeoutSeconds: 3).callTool("browser_tabs"),
            let tabs = try? DeviceLinkCodec.decode([DaemonLiveTabSummary].self, from: Data(json.utf8))
        else { return [] }
        return tabs.compactMap { tab in
            guard !tab.isPrivate, let url = tab.copiedURLString.flatMap(isHTTPURL) else { return nil }
            return ShareableTab(
                id: tab.id, spaceName: tab.spaceName ?? "", title: tab.title,
                urlString: url.absoluteString, isActive: tab.isActive)
        }
    }

    private static func openLiveAppTab(urlString: String) -> Bool {
        guard let url = isHTTPURL(urlString) else { return false }
        let args: [String: Any] = ["url": url.absoluteString, "background": false, "returnSnapshot": false]
        return (try? OhmSocketClient(timeoutSeconds: 5).callTool("browser_open", arguments: args)) != nil
    }
}

// MARK: - Daemon Persistent Identity & Paired Devices Store

private actor OhmDaemonState {
    private let hostNameOverride: String?
    let deviceLinkDir: URL
    let pairedURL: URL
    private var devices: [LinkedDevice] = []
    private var lastStamp: PairedArchiveStamp?

    init(hostNameOverride: String?) {
        self.hostNameOverride = hostNameOverride
        self.deviceLinkDir = DeviceLinkSharedStorage.directoryURL()
        self.pairedURL = DeviceLinkSharedStorage.pairedDevicesURL()
        self.lastStamp = PairedArchiveStamp.read(path: pairedURL.path)
        self.devices = Self.readPaired(from: pairedURL)
    }

    func loadOrCreateIdentity() -> DeviceIdentity {
        let hostName = hostNameOverride ?? Host.current().localizedName ?? "Mac"
        let kind: DeviceKind = hostName.localizedCaseInsensitiveContains("book") ? .macBook : .macDesktop
        // One an isolated copy of Ohm started is as isolated as that copy.
        guard ProcessInfo.processInfo.environment["OHM_ISOLATED_SESSION"] != "1" else {
            return DeviceIdentity(name: "Test Copy", kind: kind, isIsolated: true)
        }
        return DeviceLinkSharedStorage.loadOrCreateIdentity(
            name: hostName,
            kind: kind,
            fallbackDirectory: deviceLinkDir
        )
    }

    func pairedDevices() -> [LinkedDevice] {
        reloadIfChanged()
        return devices
    }

    func device(fingerprint: String) -> LinkedDevice? {
        reloadIfChanged()
        return devices.first { $0.publicKeyFingerprint == fingerprint }
    }

    private func reloadIfChanged() {
        let stamp = PairedArchiveStamp.read(path: pairedURL.path)
        if stamp == lastStamp { return }
        lastStamp = stamp
        devices = stamp == nil ? [] : Self.readPaired(from: pairedURL)
    }

    func remember(_ device: LinkedDevice) {
        do {
            try PairedDevicesFileLock.withExclusiveLock(for: pairedURL) {
                var current = try Self.readPairedOrThrowIfCorrupt(from: pairedURL)
                current.removeAll { $0.id == device.id || $0.publicKeyFingerprint == device.publicKeyFingerprint }
                current.insert(device, at: 0)
                let data = try DeviceLinkCodec.iso8601Encoder.encode(current)
                try FileManager.default.createDirectory(at: deviceLinkDir, withIntermediateDirectories: true)
                chmod(deviceLinkDir.path, 0o700)
                try data.write(to: pairedURL, options: .atomic)
                chmod(pairedURL.path, 0o600)
                devices = current
                lastStamp = PairedArchiveStamp.read(path: pairedURL.path)
            }
        } catch {
            OhmDaemonMain.log("failed to persist paired devices: \(error.localizedDescription)")
        }
    }

    private static func readPaired(from url: URL) -> [LinkedDevice] {
        (try? readPairedOrThrowIfCorrupt(from: url)) ?? []
    }

    private static func readPairedOrThrowIfCorrupt(from url: URL) throws -> [LinkedDevice] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try DeviceLinkCodec.iso8601Decoder.decode([LinkedDevice].self, from: try Data(contentsOf: url))
    }
}

// MARK: - Paired Archive Watcher

/// Observes `DeviceLink/paired.json` via its parent directory (so atomic renames keep firing)
/// with a lightweight timer fallback when the directory doesn't exist yet.
private final class PairedDevicesWatcher: @unchecked Sendable {
    private static let fallbackBackoffSeconds: [Int] = [2, 5, 15, 30, 60]

    private let directoryURL: URL
    private let fileURL: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "app.ohm.ohmd.paired-watch")
    private var dirSource: DispatchSourceFileSystemObject?
    private var fallbackTimer: DispatchSourceTimer?
    private var fallbackStep = 0
    private var lastStamp: PairedArchiveStamp?
    private var stopped = false

    init(directoryURL: URL, fileURL: URL, onChange: @escaping @Sendable () -> Void) {
        self.directoryURL = directoryURL
        self.fileURL = fileURL
        self.onChange = onChange
        self.lastStamp = PairedArchiveStamp.read(path: fileURL.path)
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.installDirSourceIfNeeded()
            self.updateFallbackTimer()
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            cancelFallbackTimer()
            dirSource?.cancel()
            dirSource = nil
        }
    }

    private func updateFallbackTimer() {
        guard dirSource == nil else {
            fallbackStep = 0
            cancelFallbackTimer()
            return
        }
        guard !stopped else { return }
        // Exponentially back off while the DeviceLink directory does not exist yet so idle `ohmd`
        // stays near zero wakeups/min.
        let delay = Self.fallbackBackoffSeconds[min(fallbackStep, Self.fallbackBackoffSeconds.count - 1)]
        fallbackStep = min(fallbackStep + 1, Self.fallbackBackoffSeconds.count - 1)
        let timer: DispatchSourceTimer
        if let existing = fallbackTimer {
            timer = existing
        } else {
            timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.checkForChange() }
            fallbackTimer = timer
            timer.resume()
        }
        timer.schedule(deadline: .now() + .seconds(delay), leeway: .seconds(max(1, delay / 4)))
    }

    private func cancelFallbackTimer() {
        fallbackTimer?.cancel()
        fallbackTimer = nil
    }

    private func installDirSourceIfNeeded() {
        guard dirSource == nil else { return }
        let fd = open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib], queue: queue)
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            if let flags = source?.data, flags.contains(.delete) || flags.contains(.rename) {
                self.dirSource?.cancel()
                self.dirSource = nil
            }
            self.checkForChange()
        }
        source.setCancelHandler { close(fd) }
        dirSource = source
        source.resume()
    }

    private func checkForChange() {
        guard !stopped else { return }
        installDirSourceIfNeeded()
        updateFallbackTimer()
        let current = PairedArchiveStamp.read(path: fileURL.path)
        guard current != lastStamp else { return }
        lastStamp = current
        onChange()
    }
}

// MARK: - Headless On-Demand Agent Runner

private actor HeadlessAgentRunner {
    private static let maxStoredSessions = 50
    private static let maxConcurrentTurns = 4
    private static let maxMessagesPerSession = 200
    private static let maxSeenTurnIDsPerSession = 64

    private struct SessionState {
        var summary: RemoteChatSessionSummary
        var messages: [RemoteChatMessage]
        var activeTurnID: UUID?
        var activeTurnWireID: String?
        var seenClientTurnIDs: [String] = []
        var nextSequence = 0
        var task: Task<Void, Never>?
        var providerID: String?
        var runtimeFingerprint: HarnessRuntimeFingerprint?
        var transport: (any HarnessTransport)?

        mutating func refreshSummary(
            preview: String, isRunning: Bool, modelLabel: String? = nil, workspacePath: String?? = nil
        ) {
            let wsPath = workspacePath ?? summary.workspacePath
            summary = RemoteChatSessionSummary(
                id: summary.id, title: summary.title, spaceName: summary.spaceName,
                preview: String(preview.prefix(160)), modelLabel: modelLabel ?? summary.modelLabel,
                workspaceName: wsPath.map { URL(fileURLWithPath: $0).lastPathComponent }, workspacePath: wsPath,
                updatedAt: Date(), isRunning: isRunning, messageCount: messages.count)
        }
    }

    private let server: DeviceLinkHostServer
    private let providerSettings: LocalProviderSettingsService
    private let approvalLedger = RemoteApprovalLedger(timeout: .seconds(86_400))
    private var sessions: [UUID: SessionState] = [:]

    init(
        server: DeviceLinkHostServer,
        providerSettings: LocalProviderSettingsService = LocalProviderSettingsService()
    ) {
        self.server = server
        self.providerSettings = providerSettings
    }

    func listSessions() -> [RemoteChatSessionSummary] {
        sessions.values.map(\.summary).sorted {
            ($0.isRunning ? 1 : 0, $0.updatedAt) > ($1.isRunning ? 1 : 0, $1.updatedAt)
        }
    }

    func currentHostLoad(memoryPressure: DeviceMemoryPressure) -> DeviceHostLoad {
        let activeTurns = sessions.values.count(where: { $0.activeTurnID != nil })
        return DeviceHostLoad.sample(
            activeTurns: activeTurns,
            maxConcurrentTurns: Self.maxConcurrentTurns,
            memoryPressure: memoryPressure)
    }

    func fetchSession(_ id: UUID) -> RemoteChatSessionDetail? { sessions[id].map(Self.detail(for:)) }

    func runOneShot(_ req: RemoteAskRequest) async -> RemoteAskResponse {
        let detail = await send(
            RemoteChatSendRequest(
                prompt: req.prompt, activeTabURL: req.activeTabURL,
                activeTabTitle: req.activeTabTitle, workspacePath: req.workspacePath))
        guard let detail else {
            return RemoteAskResponse(accepted: false, threadLabel: "", summary: "No CLI harness installed on this Mac")
        }
        return RemoteAskResponse(accepted: true, threadLabel: detail.session.title, summary: "")
    }

    func invalidateProvider(_ providerID: String) async {
        HarnessDiscovery.invalidateCache()
        for (sessionID, state) in sessions where state.providerID == providerID {
            guard state.activeTurnID == nil, let transport = state.transport,
                sessions[sessionID]?.transport === transport
            else { continue }
            sessions[sessionID]?.transport = nil
            sessions[sessionID]?.runtimeFingerprint = nil
            await transport.stop()
        }
    }

    func answerApproval(_ decision: RemoteApprovalDecisionRequest) -> Bool {
        guard
            let result = approvalLedger.resolve(
                approvalID: decision.approvalID, approved: decision.approved,
                isTurnActive: { sid, tid in self.sessions[sid]?.activeTurnID == tid })
        else { return false }
        removePendingApproval(
            approvalID: decision.approvalID, sessionID: result.sessionID, messageID: result.messageID)
        return result.answered
    }

    private func preflightSend(
        sessionID: UUID?, clientTurnID: String?
    ) -> (blocked: Bool, duplicate: RemoteChatSessionDetail?) {
        if let duplicate = duplicateSessionDetail(sessionID: sessionID, clientTurnID: clientTurnID) {
            return (true, duplicate)
        }
        guard canAcceptTurn(for: sessionID) else {
            OhmDaemonMain.log("rejected remote turn — concurrent turn limit (\(Self.maxConcurrentTurns)) reached")
            return (true, nil)
        }
        return (false, nil)
    }

    private func resolveWorkspace(for request: RemoteChatSendRequest) -> (ok: Bool, path: String?) {
        if request.clearWorkspace { return (true, nil) }
        if let requested = request.workspacePath {
            let clean = OhmWorkspaceService.validatedWorkspaceDirectory(requested)
            return (clean != nil, clean)
        }
        if let stored = request.sessionID.flatMap({ sessions[$0]?.summary.workspacePath }) {
            guard let clean = OhmWorkspaceService.validatedWorkspaceDirectory(stored) else {
                OhmDaemonMain.log("rejected stored workspace path that failed revalidation: \(stored)")
                return (false, nil)
            }
            return (true, clean)
        }
        return (true, nil)
    }

    func send(_ request: RemoteChatSendRequest) async -> RemoteChatSessionDetail? {
        let trimmedTurnID = request.turnID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientTurnID = trimmedTurnID?.isEmpty == false ? trimmedTurnID : nil
        let initialCheck = preflightSend(sessionID: request.sessionID, clientTurnID: clientTurnID)
        if initialCheck.blocked { return initialCheck.duplicate }

        let settingsService = providerSettings
        let (config, enabled) = await Task.detached(priority: .userInitiated) {
            (settingsService.loadConfig(), settingsService.enabledHarnesses())
        }.value
        let postCheck = preflightSend(sessionID: request.sessionID, clientTurnID: clientTurnID)
        if postCheck.blocked { return postCheck.duplicate }
        guard let selected = pickHarness(from: enabled, defaultProviderID: config.defaultProviderID) else { return nil }
        let providerConfig = config.providers[selected.providerID]
        let nextFingerprint = selected.runtimeFingerprint(
            credentialEpoch: ProviderAuthController.credentialEpoch(for: selected.providerID))
        let workspace = resolveWorkspace(for: request)
        guard workspace.ok else { return nil }
        let validatedWorkspace = workspace.path

        let sessionID = request.sessionID ?? UUID()
        let turnID = UUID()
        let turnWireID = clientTurnID ?? turnID.uuidString
        let assistantMessageID = UUID()
        let now = Date()

        let existing = sessions[sessionID]
        let switchedProvider = existing.map { $0.transport != nil && $0.providerID != selected.providerID } ?? false
        let reusableTransport: (any HarnessTransport)? =
            existing.flatMap {
                $0.activeTurnID == nil && $0.providerID == selected.providerID
                    && $0.runtimeFingerprint == nextFingerprint
                    ? $0.transport : nil
            }

        // Reserve turn ownership and clientTurnID synchronously BEFORE any transport teardown suspension
        // so duplicate retries hit deduplication and a racing `send` or `stop` cannot be clobbered on resume.
        let transportToStop: (any HarnessTransport)?
        if var cur = existing {
            let oldTurnID = cur.activeTurnID
            let oldTask = cur.task
            transportToStop = reusableTransport == nil ? cur.transport : nil
            Self.recordClientTurnID(clientTurnID, in: &cur)
            cur.activeTurnID = turnID
            cur.activeTurnWireID = turnWireID
            cur.task = nil
            cur.nextSequence = 0
            if reusableTransport == nil {
                cur.transport = nil
                cur.runtimeFingerprint = nil
            }
            sessions[sessionID] = cur
            if let oldTurnID {
                denyPendingApprovals(sessionID: sessionID, turnID: oldTurnID)
                oldTask?.cancel()
            }
        } else {
            transportToStop = nil
        }

        if let transportToStop {
            await transportToStop.stop()
            guard sessions[sessionID]?.activeTurnID == turnID else { return nil }
        }

        let ohmPath = URL(fileURLWithPath: OhmCLIArgParser.currentExecutablePath())
            .deletingLastPathComponent().appendingPathComponent("ohm").path
        let transport =
            reusableTransport
            ?? selected.makeTransport(ohmBinaryPath: ohmPath, ohmMCPBaseArgs: ["mcp", "--chat", sessionID.uuidString])

        var state =
            sessions[sessionID]
            ?? SessionState(
                summary: RemoteChatSessionSummary(
                    id: sessionID, title: String(request.prompt.prefix(64)), spaceName: "Headless", preview: "",
                    modelLabel: selected.displayName,
                    workspaceName: validatedWorkspace.map { URL(fileURLWithPath: $0).lastPathComponent },
                    workspacePath: validatedWorkspace, updatedAt: now, isRunning: true, messageCount: 0),
                messages: [])

        var effectivePrompt = request.prompt
        if switchedProvider {
            let priorMessages = state.messages.map {
                HarnessHandoffTurn(
                    id: $0.id, role: $0.role == "user" ? .user : .assistant,
                    text: $0.text, provider: $0.routeLabel, failed: $0.errorMessage != nil)
            }
            if let packet = OhmContextLayer.buildHandoffContext(
                messages: priorMessages, targetHarness: selected.displayName,
                activeURLs: [request.activeTabURL].compactMap { $0 }, isPrivateSpace: false)
            {
                effectivePrompt = packet.wrapping(request.prompt)
            }
        }

        state.messages.append(RemoteChatMessage(id: UUID(), role: "user", text: request.prompt, timestamp: now))
        state.messages.append(
            RemoteChatMessage(
                id: assistantMessageID, role: "assistant", text: "", timestamp: now,
                isStreaming: true, routeLabel: selected.displayName))
        Self.trimMessagesIfNeeded(in: &state)
        state.refreshSummary(
            preview: state.summary.preview, isRunning: true, modelLabel: selected.displayName,
            workspacePath: .some(validatedWorkspace))
        state.activeTurnID = turnID
        state.activeTurnWireID = turnWireID
        Self.recordClientTurnID(clientTurnID, in: &state)
        state.nextSequence = 0
        state.providerID = selected.providerID
        state.runtimeFingerprint = nextFingerprint
        state.transport = transport

        let modelID = providerConfig?.defaultModelID
        let effort = providerConfig?.defaultEffortID.flatMap(HarnessReasoningEffort.init(rawValue:)) ?? .low
        state.task = Task<Void, Never> { [weak self] in
            await self?.runTurn(
                sessionID: sessionID, turnID: turnID, turnWireID: turnWireID,
                assistantMessageID: assistantMessageID, prompt: effectivePrompt, modelID: modelID,
                effort: effort, workspacePath: validatedWorkspace,
                takenOutPages: request.takenOutPages ?? [], transport: transport)
        }
        sessions[sessionID] = state
        let detail = Self.detail(for: state)
        await pruneSessionsIfNeeded()
        return detail
    }

    func stop(_ id: UUID, turnID: String? = nil) async -> Bool {
        guard var state = sessions[id] else { return false }
        if let turnID, state.activeTurnWireID != turnID { return true }
        let stoppedTurnID = state.activeTurnID
        let stoppedTurnWireID = state.activeTurnWireID
        let sequence = nextSequence(for: id, turnID: stoppedTurnID)
        state.activeTurnID = nil
        state.activeTurnWireID = nil
        state.task?.cancel()
        state.task = nil
        let transport = state.transport
        state.transport = nil
        state.runtimeFingerprint = nil
        if let idx = state.messages.indices.last, state.messages[idx].role == "assistant" {
            state.messages[idx] = state.messages[idx].replacing(isStreaming: false, wasStopped: true)
        }
        state.refreshSummary(preview: state.messages.last?.text ?? "", isRunning: false)
        sessions[id] = state
        denyPendingApprovals(sessionID: id, turnID: stoppedTurnID)
        await transport?.stop()
        await broadcast(.stopped, sessionID: id, turnWireID: stoppedTurnWireID, sequence: sequence)
        return true
    }

    func shutdown() async {
        for id in Array(sessions.keys) { _ = await stop(id) }
    }

    // MARK: - Turn Execution

    private func runTurn(
        sessionID: UUID,
        turnID: UUID,
        turnWireID: String,
        assistantMessageID: UUID,
        prompt: String,
        modelID: String?,
        effort: HarnessReasoningEffort,
        workspacePath: String?,
        takenOutPages: [String],
        transport: any HarnessTransport
    ) async {
        let liveClient = OhmSocketClient(timeoutSeconds: 10)
        // Ohm hears which pages the person took out before the agent may ask it for any.
        let liveSocket =
            OhmSocketClient.isOwnedLiveSocket(at: URL(fileURLWithPath: liveClient.socketPath))
            ? await Task.detached { liveClient.socket(forChat: sessionID, takenOutPages: takenOutPages) }.value : nil
        guard sessions[sessionID]?.activeTurnID == turnID else { return }
        let cwd = workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let permissions = OhmDaemonMain.currentPermissions()
        let policy = AgentPolicyContext(
            trustDialMode: permissions.mode,
            approvalHandler: { [weak self] request in
                guard let self else { return false }
                return await self.requestApproval(
                    request, sessionID: sessionID, turnID: turnID, turnWireID: turnWireID,
                    messageID: assistantMessageID
                )
            },
            // Read again at each step, so Read only chosen meanwhile holds from the next one on.
            permissions: { OhmDaemonMain.currentPermissions() }
        )
        let req = HarnessRequest(
            sessionID: sessionID,
            prompt: prompt,
            model: modelID,
            reasoningEffort: effort,
            workingDirectory: cwd,
            policyContext: policy,
            permissionMode: HarnessPermissionMode(permissions.folder(cwd != nil, isPrivateSpace: false)),
            mcpSocketPath: liveSocket,
            mcpNonce: liveSocket == nil ? nil : liveClient.resolvedNonce(),
            persistSession: true
        )

        func sendEvent(_ event: RemoteAgentStreamEvent) async {
            await emit(event, sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
        }
        var accumulated = ""
        for await event in await transport.start(request: req) {
            if Task.isCancelled || sessions[sessionID]?.activeTurnID != turnID { break }
            switch event {
            case .textDelta(let chunk):
                accumulated += chunk
                updateAssistant(
                    sessionID: sessionID, messageID: assistantMessageID, text: accumulated, isStreaming: true)
                await sendEvent(.textDelta(chunk))
            case .reasoningDelta(let chunk):
                await sendEvent(.reasoningDelta(chunk))
            case .modelResolved(let model):
                await sendEvent(.modelResolved(model))
            case .toolCallStarted(let name, let callID):
                await sendEvent(.toolCallStarted(id: callID, toolName: name))
            case .toolCallDetail(let callID, let kind, let target, _, let intent):
                if target?.isEmpty == false || intent != nil {
                    await sendEvent(
                        .toolCallDetail(id: callID, detail: target ?? "", kind: kind.rawValue, intent: intent))
                }
            case .toolCallFinished(_, let callID, let isError, _):
                await sendEvent(.toolCallFinished(id: callID, isError: isError))
            case .toolCallWork(let callID, let work):
                await sendEvent(.toolCallWork(id: callID, work))
            case .toolCallOutput(let callID, let chunk):
                await sendEvent(.toolCallOutput(id: callID, chunk))
            case .approvalRequired, .usage:
                break
            case .completed(let finalText):
                let text = finalText.isEmpty ? accumulated : finalText
                updateAssistant(sessionID: sessionID, messageID: assistantMessageID, text: text, isStreaming: false)
                await sendEvent(.completed(finalText: text.utf8.count > 256_000 ? nil : text))
            case .failed(let message):
                updateAssistant(
                    sessionID: sessionID, messageID: assistantMessageID, text: accumulated, isStreaming: false,
                    errorMessage: message)
                await sendEvent(.failed(message: message))
            }
        }
        denyPendingApprovals(sessionID: sessionID, turnID: turnID)
        if sessions[sessionID]?.activeTurnID == turnID {
            sessions[sessionID]?.activeTurnID = nil
            sessions[sessionID]?.activeTurnWireID = nil
            sessions[sessionID]?.task = nil
        }
    }

    private func requestApproval(
        _ request: AgentApprovalRequest, sessionID: UUID, turnID: UUID, turnWireID: String, messageID: UUID
    ) async -> Bool {
        guard !Task.isCancelled, sessions[sessionID]?.activeTurnID == turnID else { return false }
        if request.folder != nil {
            let gate = OhmDaemonMain.currentPermissions().folder(true, isPrivateSpace: false)
            guard gate.asks else { return gate.changes }
        }
        let approvalID = request.requestID
        let wire = RemoteChatApproval(
            id: approvalID, summary: request.actionSummary, site: request.domain, toolName: request.toolName,
            detail: request.detail, isUndoable: request.proposedAction.tier < .tier2Irreversible,
            reason: request.reason)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, self.sessions[sessionID]?.activeTurnID == turnID else {
                    continuation.resume(returning: false)
                    return
                }
                self.approvalLedger.register(
                    approvalID: approvalID, sessionID: sessionID, turnID: turnID, messageID: messageID,
                    continuation: continuation, onTimeout: { [weak self] in await self?.cancelPendingApproval($0) })
                self.appendPendingApproval(wire, sessionID: sessionID, messageID: messageID)
                Task { [weak self] in
                    await self?.emitPendingApprovalIfActive(
                        wire, approvalID: approvalID, sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.cancelPendingApproval(approvalID) }
        }
    }

    private func emitPendingApprovalIfActive(
        _ approval: RemoteChatApproval, approvalID: UUID, sessionID: UUID, turnID: UUID, turnWireID: String
    ) async {
        guard approvalLedger.isPending(approvalID), sessions[sessionID]?.activeTurnID == turnID else { return }
        await emit(.approvalRequired(approval), sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
    }

    private func cancelPendingApproval(_ approvalID: UUID) {
        guard let cleared = approvalLedger.cancel(approvalID: approvalID) else { return }
        removePendingApproval(approvalID: approvalID, sessionID: cleared.sessionID, messageID: cleared.messageID)
    }

    private func denyPendingApprovals(sessionID: UUID, turnID: UUID?) {
        for cleared in approvalLedger.denyAll(sessionID: sessionID, turnID: turnID) {
            removePendingApproval(
                approvalID: cleared.approvalID, sessionID: cleared.sessionID, messageID: cleared.messageID)
        }
    }

    private func appendPendingApproval(_ approval: RemoteChatApproval, sessionID: UUID, messageID: UUID) {
        updateMessage(sessionID: sessionID, messageID: messageID) { cur in
            var list = cur.pendingApprovals ?? []
            if !list.contains(where: { $0.id == approval.id }) { list.append(approval) }
            return cur.replacing(pendingApprovals: list)
        }
    }

    private func removePendingApproval(approvalID: UUID, sessionID: UUID, messageID: UUID) {
        updateMessage(sessionID: sessionID, messageID: messageID) { cur in
            let remaining = (cur.pendingApprovals ?? []).filter { $0.id != approvalID }
            return cur.replacing(pendingApprovals: remaining.isEmpty ? nil : remaining)
        }
    }

    private func updateMessage(
        sessionID: UUID, messageID: UUID, _ transform: (RemoteChatMessage) -> RemoteChatMessage
    ) {
        guard var state = sessions[sessionID], let idx = state.messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        state.messages[idx] = transform(state.messages[idx])
        sessions[sessionID] = state
    }

    private func nextSequence(for sessionID: UUID, turnID: UUID?) -> Int? {
        guard let turnID, var state = sessions[sessionID], state.activeTurnID == turnID else { return nil }
        state.nextSequence += 1
        sessions[sessionID] = state
        return state.nextSequence
    }

    private func emit(_ event: RemoteAgentStreamEvent, sessionID: UUID, turnID: UUID, turnWireID: String) async {
        let seq = nextSequence(for: sessionID, turnID: turnID)
        await broadcast(event, sessionID: sessionID, turnWireID: turnWireID, sequence: seq)
    }

    private func broadcast(
        _ event: RemoteAgentStreamEvent, sessionID: UUID, turnWireID: String?, sequence: Int?
    ) async {
        guard let wire = try? event.toLinkEvent(sessionID: sessionID, turnID: turnWireID, sequence: sequence) else {
            return
        }
        await server.broadcastEvent(wire, requiredScope: .approve)
    }

    private func updateAssistant(
        sessionID: UUID, messageID: UUID, text: String, isStreaming: Bool, errorMessage: String? = nil
    ) {
        guard var state = sessions[sessionID] else { return }
        if let idx = state.messages.firstIndex(where: { $0.id == messageID }) {
            let cur = state.messages[idx]
            state.messages[idx] = RemoteChatMessage(
                id: cur.id, role: "assistant", text: text, timestamp: cur.timestamp,
                isStreaming: isStreaming, routeLabel: cur.routeLabel, errorMessage: errorMessage)
        }
        state.refreshSummary(preview: text, isRunning: isStreaming)
        sessions[sessionID] = state
    }

    private func duplicateSessionDetail(sessionID: UUID?, clientTurnID: String?) -> RemoteChatSessionDetail? {
        guard let sessionID, let clientTurnID, let existing = sessions[sessionID],
            existing.activeTurnWireID == clientTurnID || existing.seenClientTurnIDs.contains(clientTurnID)
        else { return nil }
        return Self.detail(for: existing)
    }

    private static func detail(for state: SessionState) -> RemoteChatSessionDetail {
        RemoteChatSessionDetail(session: state.summary, messages: state.messages).boundedForTransport()
    }

    private static func recordClientTurnID(_ clientTurnID: String?, in state: inout SessionState) {
        guard let clientTurnID, !state.seenClientTurnIDs.contains(clientTurnID) else { return }
        state.seenClientTurnIDs.append(clientTurnID)
        if state.seenClientTurnIDs.count > maxSeenTurnIDsPerSession {
            state.seenClientTurnIDs.removeFirst(state.seenClientTurnIDs.count - maxSeenTurnIDsPerSession)
        }
    }

    private func pruneSessionsIfNeeded() async {
        guard sessions.count > Self.maxStoredSessions else { return }
        let sortedIdle = sessions.values
            .filter { !$0.summary.isRunning && $0.activeTurnID == nil }
            .sorted { $0.summary.updatedAt < $1.summary.updatedAt }
        var evictedTransports: [any HarnessTransport] = []
        for victim in sortedIdle.prefix(sessions.count - Self.maxStoredSessions) {
            if let transport = sessions.removeValue(forKey: victim.summary.id)?.transport {
                evictedTransports.append(transport)
            }
        }
        for transport in evictedTransports { await transport.stop() }
    }

    private func canAcceptTurn(for sessionID: UUID?) -> Bool {
        var activeOtherTurns = 0
        for state in sessions.values where state.activeTurnID != nil && state.summary.id != sessionID {
            activeOtherTurns += 1
        }
        return activeOtherTurns < Self.maxConcurrentTurns
    }

    private static func trimMessagesIfNeeded(in state: inout SessionState) {
        guard state.messages.count > maxMessagesPerSession else { return }
        state.messages.removeFirst(state.messages.count - maxMessagesPerSession)
    }

    private func pickHarness(from harnesses: [DiscoveredHarness], defaultProviderID: String?) -> DiscoveredHarness? {
        if let defaultProviderID, let preferred = harnesses.first(where: { $0.providerID == defaultProviderID }) {
            return preferred
        }
        return [HarnessKind.claudeCode, .codex, .acp].lazy.compactMap { kind in
            harnesses.first { $0.harnessKind == kind }
        }.first
    }
}

// MARK: - Local Control Socket for `ohm devices` CLI Delegation

/// What `ohmd` does for the `ohm devices` commands sent to its control socket.
private struct DaemonLocalControl: Sendable {
    private static let dialHandshakeTimeout: Duration = .seconds(8)

    let state: OhmDaemonState
    let identity: DeviceIdentity
    let server: DeviceLinkHostServer

    func makeSocket(at url: URL) -> LocalUnixJSONControlServer {
        LocalUnixJSONControlServer(socketURL: url, maxLineBytes: 256 * 1024, readTimeout: .seconds(10)) {
            action, line in
            OhmJSON.string(await dispatch(action: action, params: OhmJSON.parseObject(line) ?? [:]))
        }
    }

    private func fail(_ message: String) -> [String: Any] { ["ok": false, "error": message] }

    private func resolvePeer(named targetName: String) async -> LinkedDevice? {
        await state.pairedDevices().first {
            $0.id.uuidString.caseInsensitiveCompare(targetName) == .orderedSame
                || $0.name.localizedCaseInsensitiveCompare(targetName) == .orderedSame
        }
    }

    private func dispatch(action: String, params: [String: Any]) async -> [String: Any] {
        switch action {
        case "status":
            let hosting = await server.isHosting
            let port = await server.listeningPort
            let ts = await TailscaleRouteDetector.detectNodeInfo()
            var reply: [String: Any] = [
                "ok": true, "source": "ohmd", "host": identity.name, "deviceID": identity.deviceID.uuidString,
                "fingerprint": identity.shortFingerprint, "isHosting": hosting, "pid": Int(getpid()),
            ]
            if let port { reply["listeningPort"] = Int(port) }
            if let dns = ts.magicDNSName { reply["tailscaleDNS"] = dns }
            if let ip = ts.ipv4 { reply["tailscaleIPv4"] = ip }
            return reply
        case "pair":
            let port = await server.waitUntilListeningPortReady(timeout: .seconds(2))
            let routes = await TailscaleRouteDetector.buildHostRoutes(serviceName: identity.name, port: port)
            let invite = await server.startPairingCeremony(routes: routes)
            var reply: [String: Any] = [
                "ok": true, "url": invite.toUniversalURL()?.absoluteString ?? "",
                "routes": routes.map { route -> [String: Any] in
                    var obj: [String: Any] = ["kind": route.kind.rawValue, "endpoint": route.endpoint]
                    if let p = route.port { obj["port"] = p }
                    return obj
                },
            ]
            if let port { reply["listeningPort"] = Int(port) }
            return reply
        case "tabs", "open", "send", "steer", "stop":
            guard let targetName = params["device"] as? String else { return fail("Missing device name or ID") }
            guard let peer = await resolvePeer(named: targetName) else {
                return fail("No paired device matching '\(targetName)'")
            }
            do {
                let client = try await dialPeer(peer)
                defer { Task { await client.close() } }
                switch action {
                case "tabs":
                    return ["ok": true, "tabs": OhmJSON.object(try await client.listShareableTabs())]
                case "open":
                    guard let url = params["url"] as? String else { return fail("Missing url") }
                    try await client.sendTab(urlString: url, title: nil)
                    return ["ok": true]
                case "send", "steer":
                    guard let prompt = params["prompt"] as? String else { return fail("Missing prompt") }
                    var sessionID: UUID?
                    if let rawSession = params["sessionID"] as? String {
                        guard let parsed = UUID(uuidString: rawSession) else {
                            return fail("Invalid session ID '\(rawSession)'")
                        }
                        sessionID = parsed
                    }
                    let req = RemoteChatSendRequest(
                        sessionID: sessionID, prompt: prompt, steer: action == "steer",
                        workspacePath: params["cwd"] as? String)
                    return ["ok": true, "session": OhmJSON.object(try await client.sendChatMessage(req))]
                case "stop":
                    guard let rawSession = params["sessionID"] as? String, let sessionID = UUID(uuidString: rawSession)
                    else { return fail("Missing or invalid sessionID") }
                    return ["ok": try await client.stopChatSession(sessionID)]
                default:
                    return fail("Unknown action")
                }
            } catch {
                return fail(error.localizedDescription)
            }
        default:
            return fail("Unknown action '\(action)'")
        }
    }

    private func dialPeer(_ device: LinkedDevice) async throws -> DeviceLinkClient {
        let routes =
            device.routes.isEmpty
            ? [LinkRoute(kind: .bonjourLAN, endpoint: device.name, serviceName: device.name)] : device.routes
        let established = try await DeviceLinkRouteDialer.dial(
            routes: routes, localIdentity: identity, expectedPeerFingerprint: device.publicKeyFingerprint,
            lanTransport: LANLinkTransport(identity: identity), directTransport: DirectURLLinkTransport(),
            attemptTimeout: Self.dialHandshakeTimeout)
        let session = LinkSession(channel: established.channel, grantedScope: device.grantedScope)
        await session.start()
        return DeviceLinkClient(session: session)
    }
}

extension RemoteChatMessage {
    fileprivate func replacing(
        isStreaming: Bool? = nil,
        wasStopped: Bool?? = nil,
        pendingApprovals: [RemoteChatApproval]?? = nil
    ) -> RemoteChatMessage {
        RemoteChatMessage(
            id: id, role: role, text: text, timestamp: timestamp,
            isStreaming: isStreaming ?? self.isStreaming, routeLabel: routeLabel, errorMessage: errorMessage,
            wasStopped: wasStopped ?? self.wasStopped, memoryReceipts: memoryReceipts,
            pendingApprovals: pendingApprovals ?? self.pendingApprovals, actionReceipts: actionReceipts)
    }
}

private final class DaemonMemoryPressure: @unchecked Sendable {
    private let state = Mutex<DeviceMemoryPressure>(.normal)
    private let queue = DispatchQueue(label: "app.ohm.ohmd.memory-pressure")
    private var source: (any DispatchSourceMemoryPressure)?

    var current: DeviceMemoryPressure { state.withLock { $0 } }

    func start() {
        queue.sync {
            guard source == nil else { return }
            let monitor = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical], queue: queue)
            monitor.setEventHandler { [weak self, weak monitor] in
                guard let self, let monitor else { return }
                let data = monitor.data
                let next: DeviceMemoryPressure =
                    data.contains(.critical) ? .critical : data.contains(.warning) ? .warning : .normal
                self.state.withLock { $0 = next }
            }
            source = monitor
            monitor.resume()
        }
    }

    func stop() {
        queue.sync {
            source?.cancel()
            source = nil
        }
    }
}
