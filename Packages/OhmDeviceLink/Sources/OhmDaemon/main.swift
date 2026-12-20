import Darwin
import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Synchronization

/// Headless Swift daemon (`ohmd`) for Ohm native multi-Mac support.
/// Hosts `DeviceLinkHostServer` (Bonjour LAN) using the same Keychain identity and `paired.json`
/// store as `Ohm.app`, spawns on-demand CLI harnesses (`claude`, `codex`, `acp`) strictly in Guard
/// mode only while a turn is active (~12 MB idle RSS), and bridges live tab requests to `Ohm.app`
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
                  --pair                Start a pairing ceremony and print the universal invite link & code
                  --name <host-name>    Override the advertised Mac name (defaults to local hostname)
                """)
            return
        }

        let printInvite = args.contains("--pair") || args.contains("--print-invite")
        var hostNameOverride: String?
        if let idx = args.firstIndex(of: "--name"), idx + 1 < args.count {
            hostNameOverride = args[idx + 1]
        }

        let serviceManager = OhmServiceManager()
        // Refuse to clobber an already-running `ohmd`. If `--pair` was requested, ask the live daemon
        // to start a pairing ceremony over its local `0600` control socket instead.
        if let liveStatus = try? serviceManager.callControl(["action": "status"], timeoutSeconds: 2),
            liveStatus["ok"] as? Bool == true
        {
            if printInvite {
                do {
                    let reply = try serviceManager.callControl(["action": "pair"], timeoutSeconds: 5)
                    if reply["ok"] as? Bool == true {
                        if let code = reply["code"] as? String { print("Pairing code: \(code)") }
                        if let url = reply["url"] as? String { print("Invite link:  \(url)") }
                        fflush(stdout)
                        return
                    }
                    fputs("ohmd: pairing failed: \(reply["error"] as? String ?? "unknown error")\n", stderr)
                } catch {
                    fputs("ohmd: pairing request failed: \(error.localizedDescription)\n", stderr)
                }
                exit(1)
            }
            let pid = (liveStatus["pid"] as? Int).map { " (PID \($0))" } ?? ""
            fputs("ohmd: already running\(pid).\n", stderr)
            return
        }

        let state = OhmDaemonState(hostNameOverride: hostNameOverride)
        let identity = await state.loadOrCreateIdentity()
        let server = DeviceLinkHostServer(
            identity: identity,
            transport: LANLinkTransport(localDeviceID: identity.deviceID),
            lookupPeer: { fingerprint in await state.device(fingerprint: fingerprint) },
            lookupTrustDial: { Self.currentTrustDial() },
            onPeerPaired: { device in await state.remember(device) }
        )

        let providerSettings = LocalProviderSettingsService()
        let runner = HeadlessAgentRunner(server: server, providerSettings: providerSettings)

        await server.register(
            TabsLinkCapability(
                fetchShareableTabs: {
                    Self.fetchLiveAppTabs()
                },
                onReceiveSharedTab: { request, _ in
                    Self.openLiveAppTab(urlString: request.urlString)
                }
            )
        )

        await server.register(
            AgentRelayCapability(
                onListChatSessions: { await runner.listSessions() },
                onFetchChatSession: { id in await runner.fetchSession(id) },
                onSendChatMessage: { request, _ in await runner.send(request) },
                onStopChatSession: { id, _ in await runner.stop(id) },
                onFetchProviderSettings: { forceRefresh in
                    await Task.detached(priority: .userInitiated) {
                        providerSettings.snapshot(forceRefresh: forceRefresh).redactedForRemote()
                    }.value
                },
                onUpdateProviderSettings: { patch, _ in
                    let localOnlyFields = patch.localOnlyRemoteFields
                    guard localOnlyFields.isEmpty else {
                        fputs(
                            "ohmd: rejected remote update to local-only fields: \(localOnlyFields.joined(separator: ", "))\n",
                            stderr
                        )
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
                        fputs("ohmd: failed to persist provider settings: \(error.localizedDescription)\n", stderr)
                        return nil
                    }
                },
                onRunRemoteAsk: { request, _ in await runner.runOneShot(request) }
            )
        )

        await server.register(
            ApprovalsLinkCapability { decision, _ in
                await runner.answerApproval(decision)
            }
        )

        await server.startHosting()

        let pairedWatcher = PairedDevicesWatcher(
            directoryURL: state.deviceLinkDir,
            fileURL: state.pairedURL,
            onChange: {
                Task { await server.updateAllTrustDials(Self.currentTrustDial()) }
            }
        )
        pairedWatcher.start()

        let controlServer = DaemonLocalControlServer(
            state: state,
            identity: identity,
            server: server,
            socketURL: serviceManager.controlSocketURL
        )
        do {
            try await controlServer.start()
        } catch {
            fputs("ohmd: failed to bind local control socket: \(error.localizedDescription)\n", stderr)
            await server.stopHosting()
            exit(1)
        }

        fputs("ohmd: hosting '\(identity.name)' (fp: \(identity.shortFingerprint))\n", stderr)

        if printInvite {
            let routes = [LinkRoute(kind: .bonjourLAN, endpoint: identity.name, serviceName: identity.name)]
            let invite = await server.startPairingCeremony(routes: routes)
            print("Pairing code: \(invite.formattedCode)")
            if let url = invite.toUniversalURL() {
                print("Invite link:  \(url.absoluteString)")
            }
            fflush(stdout)
        }

        // Retain signal sources for the entire lifetime of the daemon so SIGTERM / SIGINT
        // cleanly shut down child harnesses, control socket, and Bonjour hosting.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        let resumed = Mutex(false)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let trigger: @Sendable () -> Void = {
                let shouldResume = resumed.withLock { flag -> Bool in
                    if flag { return false }
                    flag = true
                    return true
                }
                if shouldResume {
                    continuation.resume()
                }
            }
            sigterm.setEventHandler(handler: trigger)
            sigint.setEventHandler(handler: trigger)
            sigterm.resume()
            sigint.resume()
        }
        sigterm.cancel()
        sigint.cancel()

        pairedWatcher.stop()
        await controlServer.stop()
        await runner.shutdown()
        await server.stopHosting()
        SubprocessLifecycle.terminateAllTrackedProcessGroupsSynchronously()
    }

    // MARK: - Live Ohm.app Bridge

    static func currentTrustDial() -> TrustDialMode {
        let defaults = UserDefaults(suiteName: "app.ohm.browser") ?? .standard
        return defaults.string(forKey: "ohm.ask.trustDial")
            .flatMap(TrustDialMode.init(rawValue:)) ?? .ask
    }

    private struct DaemonLiveTabSummary: Decodable {
        let id: UUID
        let spaceName: String?
        let title: String
        let copiedURLString: String?
        let isPrivate: Bool
        let isActive: Bool
    }

    private static func fetchLiveAppTabs() -> [ShareableTab] {
        let client = OhmSocketClient(timeoutSeconds: 3)
        guard let json = try? client.callTool("browser_tabs"),
            let tabs = try? JSONDecoder().decode([DaemonLiveTabSummary].self, from: Data(json.utf8))
        else { return [] }
        return
            tabs
            .filter { !$0.isPrivate }
            .compactMap { tab in
                guard let copiedURLString = tab.copiedURLString,
                    let url = URL(string: copiedURLString),
                    let scheme = url.scheme?.lowercased(),
                    scheme == "http" || scheme == "https"
                else { return nil }
                return ShareableTab(
                    id: tab.id,
                    spaceName: tab.spaceName ?? "",
                    title: tab.title,
                    urlString: url.absoluteString,
                    isActive: tab.isActive
                )
            }
    }

    private static func openLiveAppTab(urlString: String) -> Bool {
        guard let url = URL(string: urlString),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        else { return false }
        let client = OhmSocketClient(timeoutSeconds: 5)
        if (try? client.callTool(
            "browser_open", arguments: ["url": url.absoluteString, "background": false, "returnSnapshot": false]))
            != nil
        {
            return true
        }
        return false
    }
}

// MARK: - Daemon Persistent Identity & Paired Devices Store

private actor OhmDaemonState {
    private let hostNameOverride: String?
    let deviceLinkDir: URL
    let pairedURL: URL
    private var devices: [LinkedDevice] = []

    init(hostNameOverride: String?) {
        self.hostNameOverride = hostNameOverride
        self.deviceLinkDir = DeviceLinkSharedStorage.directoryURL()
        self.pairedURL = DeviceLinkSharedStorage.pairedDevicesURL()
        self.devices = Self.readPaired(from: pairedURL)
    }

    func loadOrCreateIdentity() -> DeviceIdentity {
        let hostName = hostNameOverride ?? Host.current().localizedName ?? "Mac"
        let kind: DeviceKind = hostName.localizedCaseInsensitiveContains("book") ? .macBook : .macDesktop
        return DeviceLinkSharedStorage.loadOrCreateIdentity(
            name: hostName,
            kind: kind,
            fallbackDirectory: deviceLinkDir
        )
    }

    func pairedDevices() -> [LinkedDevice] {
        devices = Self.readPaired(from: pairedURL)
        return devices
    }

    func device(fingerprint: String) -> LinkedDevice? {
        devices = Self.readPaired(from: pairedURL)
        return devices.first { $0.publicKeyFingerprint == fingerprint }
    }

    func remember(_ device: LinkedDevice) {
        do {
            try PairedDevicesFileLock.withExclusiveLock(for: pairedURL) {
                var current = try Self.readPairedOrThrowIfCorrupt(from: pairedURL)
                current.removeAll { $0.id == device.id || $0.publicKeyFingerprint == device.publicKeyFingerprint }
                current.insert(device, at: 0)
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(current)
                try FileManager.default.createDirectory(at: deviceLinkDir, withIntermediateDirectories: true)
                chmod(deviceLinkDir.path, 0o700)
                try data.write(to: pairedURL, options: .atomic)
                chmod(pairedURL.path, 0o600)
                devices = current
            }
        } catch {
            fputs("ohmd: failed to persist paired devices: \(error.localizedDescription)\n", stderr)
        }
    }

    private static func readPaired(from url: URL) -> [LinkedDevice] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([LinkedDevice].self, from: data)) ?? []
    }

    private static func readPairedOrThrowIfCorrupt(from url: URL) throws -> [LinkedDevice] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([LinkedDevice].self, from: data)
    }
}

// MARK: - Paired Archive Watcher

/// Observes `DeviceLink/paired.json` via its parent directory (so atomic renames keep firing)
/// with a lightweight timer fallback when the directory doesn't exist yet.
private final class PairedDevicesWatcher: @unchecked Sendable {
    private struct FileStamp: Equatable {
        let inode: ino_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private let directoryURL: URL
    private let fileURL: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "app.ohm.ohmd.paired-watch")
    private var dirSource: DispatchSourceFileSystemObject?
    private var fallbackTimer: DispatchSourceTimer?
    private var lastStamp: FileStamp?
    private var stopped = false

    init(directoryURL: URL, fileURL: URL, onChange: @escaping @Sendable () -> Void) {
        self.directoryURL = directoryURL
        self.fileURL = fileURL
        self.onChange = onChange
        self.lastStamp = Self.readStamp(path: fileURL.path)
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.installDirSourceIfNeeded()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(500))
            timer.setEventHandler { [weak self] in
                self?.checkForChange()
            }
            self.fallbackTimer = timer
            timer.resume()
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            fallbackTimer?.cancel()
            fallbackTimer = nil
            dirSource?.cancel()
            dirSource = nil
        }
    }

    private func installDirSourceIfNeeded() {
        guard dirSource == nil else { return }
        let fd = open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self else { return }
            if let flags = source?.data, flags.contains(.delete) || flags.contains(.rename) {
                self.dirSource?.cancel()
                self.dirSource = nil
            }
            self.checkForChange()
        }
        source.setCancelHandler {
            close(fd)
        }
        dirSource = source
        source.resume()
    }

    private func checkForChange() {
        guard !stopped else { return }
        installDirSourceIfNeeded()
        let current = Self.readStamp(path: fileURL.path)
        guard current != lastStamp else { return }
        lastStamp = current
        onChange()
    }

    private static func readStamp(path: String) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return FileStamp(
            inode: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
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
    }

    private let server: DeviceLinkHostServer
    private let providerSettings: LocalProviderSettingsService
    private let approvalLedger = RemoteApprovalLedger(timeout: .seconds(180))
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

    func fetchSession(_ id: UUID) -> RemoteChatSessionDetail? {
        guard let state = sessions[id] else { return nil }
        return RemoteChatSessionDetail(session: state.summary, messages: state.messages).boundedForTransport()
    }

    func runOneShot(_ req: RemoteAskRequest) async -> RemoteAskResponse {
        let detail = await send(
            RemoteChatSendRequest(
                prompt: req.prompt,
                activeTabURL: req.activeTabURL,
                activeTabTitle: req.activeTabTitle,
                workspacePath: req.workspacePath
            ))
        guard let detail else {
            return RemoteAskResponse(accepted: false, threadLabel: "", summary: "No CLI harness installed on this Mac")
        }
        return RemoteAskResponse(accepted: true, threadLabel: detail.session.title, summary: "")
    }

    func invalidateProvider(_ providerID: String) async {
        HarnessDiscovery.invalidateCache()
        let matching = sessions.filter { $0.value.providerID == providerID }
        for (sessionID, state) in matching {
            guard state.activeTurnID == nil, let transport = state.transport else { continue }
            guard sessions[sessionID]?.transport === transport else { continue }
            sessions[sessionID]?.transport = nil
            sessions[sessionID]?.runtimeFingerprint = nil
            await transport.stop()
        }
    }

    func answerApproval(_ decision: RemoteApprovalDecisionRequest) -> Bool {
        guard
            let result = approvalLedger.resolve(
                approvalID: decision.approvalID,
                approved: decision.approved,
                isTurnActive: { sid, tid in self.sessions[sid]?.activeTurnID == tid }
            )
        else { return false }
        removePendingApproval(
            approvalID: decision.approvalID, sessionID: result.sessionID, messageID: result.messageID)
        return result.answered
    }

    func send(_ request: RemoteChatSendRequest) async -> RemoteChatSessionDetail? {
        let clientTurnID: String? = {
            guard let raw = request.turnID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return raw
        }()
        if let duplicate = duplicateSessionDetail(sessionID: request.sessionID, clientTurnID: clientTurnID) {
            return duplicate
        }
        guard canAcceptTurn(for: request.sessionID) else {
            fputs("ohmd: rejected remote turn — concurrent turn limit (\(Self.maxConcurrentTurns)) reached\n", stderr)
            return nil
        }

        let settingsService = providerSettings
        let (config, enabled) = await Task.detached(priority: .userInitiated) {
            (settingsService.loadConfig(), settingsService.enabledHarnesses())
        }.value
        if let duplicate = duplicateSessionDetail(sessionID: request.sessionID, clientTurnID: clientTurnID) {
            return duplicate
        }
        guard canAcceptTurn(for: request.sessionID) else {
            fputs("ohmd: rejected remote turn — concurrent turn limit (\(Self.maxConcurrentTurns)) reached\n", stderr)
            return nil
        }
        guard let selected = pickHarness(from: enabled, defaultProviderID: config.defaultProviderID) else { return nil }
        let providerConfig = config.providers[selected.providerID]
        let nextFingerprint = selected.runtimeFingerprint(
            credentialEpoch: ProviderAuthController.credentialEpoch(for: selected.providerID)
        )

        let validatedWorkspace: String?
        if request.clearWorkspace {
            validatedWorkspace = nil
        } else if let requestedPath = request.workspacePath {
            guard let clean = Self.validatedWorkspaceDirectory(requestedPath) else { return nil }
            validatedWorkspace = clean
        } else if let storedPath = request.sessionID.flatMap({ sessions[$0]?.summary.workspacePath }) {
            guard let clean = Self.validatedWorkspaceDirectory(storedPath) else {
                fputs("ohmd: rejected stored workspace path that failed revalidation: \(storedPath)\n", stderr)
                return nil
            }
            validatedWorkspace = clean
        } else {
            validatedWorkspace = nil
        }

        let sessionID = request.sessionID ?? UUID()
        let turnID = UUID()
        let turnWireID = clientTurnID ?? turnID.uuidString
        let assistantMessageID = UUID()
        let now = Date()

        let switchedProvider =
            sessions[sessionID].map { $0.transport != nil && $0.providerID != selected.providerID } ?? false
        let reusableTransport: (any HarnessTransport)? = {
            guard let existing = sessions[sessionID],
                existing.activeTurnID == nil,
                let kept = existing.transport,
                existing.providerID == selected.providerID,
                existing.runtimeFingerprint == nextFingerprint
            else { return nil }
            return kept
        }()

        // Reserve turn ownership and clientTurnID synchronously BEFORE any transport teardown suspension
        // so duplicate retries hit deduplication and a racing `send` or `stop` cannot be clobbered on resume.
        let transportToStop: (any HarnessTransport)?
        if var existing = sessions[sessionID] {
            let oldTurnID = existing.activeTurnID
            let oldTask = existing.task
            let oldTransport = existing.transport
            Self.recordClientTurnID(clientTurnID, in: &existing)
            existing.activeTurnID = turnID
            existing.activeTurnWireID = turnWireID
            existing.task = nil
            existing.nextSequence = 0
            if reusableTransport == nil {
                transportToStop = oldTransport
                existing.transport = nil
                existing.runtimeFingerprint = nil
            } else {
                transportToStop = nil
            }
            sessions[sessionID] = existing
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
            .deletingLastPathComponent()
            .appendingPathComponent("ohm")
            .path
        let transport = reusableTransport ?? selected.makeTransport(ohmBinaryPath: ohmPath)

        var state =
            sessions[sessionID]
            ?? SessionState(
                summary: RemoteChatSessionSummary(
                    id: sessionID,
                    title: String(request.prompt.prefix(64)),
                    spaceName: "Headless",
                    preview: "",
                    modelLabel: selected.displayName,
                    workspaceName: validatedWorkspace.map { URL(fileURLWithPath: $0).lastPathComponent },
                    workspacePath: validatedWorkspace,
                    updatedAt: now,
                    isRunning: true,
                    messageCount: 0
                ),
                messages: []
            )

        var effectivePrompt = request.prompt
        if switchedProvider {
            let priorMessages = state.messages.map { msg in
                HarnessHandoffTurn(
                    id: msg.id,
                    role: msg.role == "user" ? .user : .assistant,
                    text: msg.text,
                    provider: msg.routeLabel,
                    failed: msg.errorMessage != nil
                )
            }
            if let packet = OhmContextLayer.buildHandoffContext(
                messages: priorMessages,
                targetHarness: selected.displayName,
                activeURLs: [request.activeTabURL].compactMap { $0 },
                isPrivateSpace: false
            ) {
                effectivePrompt = packet.wrapping(request.prompt)
            }
        }

        state.messages.append(RemoteChatMessage(id: UUID(), role: "user", text: request.prompt, timestamp: now))
        state.messages.append(
            RemoteChatMessage(
                id: assistantMessageID, role: "assistant", text: "", timestamp: now, isStreaming: true,
                routeLabel: selected.displayName))
        Self.trimMessagesIfNeeded(in: &state)
        state.summary = RemoteChatSessionSummary(
            id: sessionID,
            title: state.summary.title,
            spaceName: state.summary.spaceName,
            preview: String(state.summary.preview.prefix(160)),
            modelLabel: selected.displayName,
            workspaceName: validatedWorkspace.map { URL(fileURLWithPath: $0).lastPathComponent },
            workspacePath: validatedWorkspace,
            updatedAt: now,
            isRunning: true,
            messageCount: state.messages.count
        )
        state.activeTurnID = turnID
        state.activeTurnWireID = turnWireID
        Self.recordClientTurnID(clientTurnID, in: &state)
        state.nextSequence = 0
        state.providerID = selected.providerID
        state.runtimeFingerprint = nextFingerprint
        state.transport = transport

        let modelID = providerConfig?.defaultModelID
        let effort = providerConfig?.defaultEffortID.flatMap(HarnessReasoningEffort.init(rawValue:)) ?? .low
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.runTurn(
                sessionID: sessionID,
                turnID: turnID,
                turnWireID: turnWireID,
                assistantMessageID: assistantMessageID,
                prompt: effectivePrompt,
                modelID: modelID,
                effort: effort,
                workspacePath: validatedWorkspace,
                transport: transport
            )
        }
        state.task = task
        sessions[sessionID] = state
        let detail = RemoteChatSessionDetail(session: state.summary, messages: state.messages).boundedForTransport()
        await pruneSessionsIfNeeded()
        return detail
    }

    func stop(_ id: UUID) async -> Bool {
        guard var state = sessions[id] else { return false }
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
            let cur = state.messages[idx]
            state.messages[idx] = RemoteChatMessage(
                id: cur.id, role: "assistant", text: cur.text, timestamp: cur.timestamp,
                isStreaming: false, routeLabel: cur.routeLabel, wasStopped: true)
        }
        state.summary = RemoteChatSessionSummary(
            id: state.summary.id, title: state.summary.title, spaceName: state.summary.spaceName,
            preview: String((state.messages.last?.text ?? "").prefix(160)), modelLabel: state.summary.modelLabel,
            workspaceName: state.summary.workspaceName, workspacePath: state.summary.workspacePath,
            updatedAt: Date(), isRunning: false, messageCount: state.messages.count)
        sessions[id] = state
        denyPendingApprovals(sessionID: id, turnID: stoppedTurnID)
        if let transport {
            await transport.stop()
        }
        await broadcast(.stopped, sessionID: id, turnWireID: stoppedTurnWireID, sequence: sequence)
        return true
    }

    func shutdown() async {
        for id in Array(sessions.keys) {
            _ = await stop(id)
        }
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
        transport: any HarnessTransport
    ) async {
        let liveClient = OhmSocketClient()
        let liveSocket =
            OhmSocketClient.isOwnedLiveSocket(at: URL(fileURLWithPath: liveClient.socketPath))
            ? liveClient.socketPath : nil
        let cwd = workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        // Remote turns always run in Guard mode; never escalate to `.fullAccess` from a peer request.
        let policy = AgentPolicyContext(
            trustDialMode: OhmDaemonMain.currentTrustDial(),
            approvalHandler: { [weak self] request in
                guard let self else { return false }
                return await self.requestApproval(
                    request, sessionID: sessionID, turnID: turnID, turnWireID: turnWireID,
                    messageID: assistantMessageID
                )
            }
        )
        let req = HarnessRequest(
            sessionID: sessionID,
            prompt: prompt,
            model: modelID,
            reasoningEffort: effort,
            workingDirectory: cwd,
            policyContext: policy,
            permissionMode: .guardMode,
            mcpSocketPath: liveSocket,
            mcpNonce: liveSocket == nil ? nil : liveClient.resolvedNonce(),
            persistSession: true
        )

        var accumulated = ""
        for await event in await transport.start(request: req) {
            if Task.isCancelled || sessions[sessionID]?.activeTurnID != turnID { break }
            switch event {
            case .textDelta(let chunk):
                accumulated += chunk
                updateAssistant(
                    sessionID: sessionID, messageID: assistantMessageID, text: accumulated, isStreaming: true)
                await emit(.textDelta(chunk), sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
            case .reasoningDelta(let chunk):
                await emit(.reasoningDelta(chunk), sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
            case .modelResolved(let model):
                await emit(.modelResolved(model), sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
            case .toolCallStarted(let name, let callID):
                await emit(
                    .toolCallStarted(id: callID, toolName: name),
                    sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
            case .toolCallDetail(let callID, _, let target, _):
                if let target {
                    await emit(
                        .toolCallDetail(id: callID, detail: target),
                        sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
                }
            case .toolCallFinished(_, let callID, let isError):
                await emit(
                    .toolCallFinished(id: callID, isError: isError),
                    sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
            case .approvalRequired, .usage:
                break
            case .completed(let finalText):
                let text = finalText.isEmpty ? accumulated : finalText
                updateAssistant(sessionID: sessionID, messageID: assistantMessageID, text: text, isStreaming: false)
                let wireFinalText = text.utf8.count > 256_000 ? nil : text
                await emit(
                    .completed(finalText: wireFinalText), sessionID: sessionID, turnID: turnID,
                    turnWireID: turnWireID)
            case .failed(let message):
                updateAssistant(
                    sessionID: sessionID, messageID: assistantMessageID, text: accumulated, isStreaming: false,
                    errorMessage: message)
                await emit(.failed(message: message), sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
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
        _ request: AgentApprovalRequest,
        sessionID: UUID,
        turnID: UUID,
        turnWireID: String,
        messageID: UUID
    ) async -> Bool {
        guard !Task.isCancelled, sessions[sessionID]?.activeTurnID == turnID else { return false }
        let approvalID = request.requestID
        let wire = RemoteChatApproval(
            id: approvalID,
            summary: request.actionSummary,
            site: request.domain,
            toolName: request.toolName,
            detail: request.detail,
            isUndoable: request.proposedAction.tier < .tier2Irreversible
        )
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, self.sessions[sessionID]?.activeTurnID == turnID else {
                    continuation.resume(returning: false)
                    return
                }
                self.approvalLedger.register(
                    approvalID: approvalID,
                    sessionID: sessionID,
                    turnID: turnID,
                    messageID: messageID,
                    continuation: continuation,
                    onTimeout: { [weak self] id in
                        await self?.cancelPendingApproval(id)
                    }
                )
                self.appendPendingApproval(wire, sessionID: sessionID, messageID: messageID)
                Task { [weak self] in
                    await self?.emitPendingApprovalIfActive(
                        wire, approvalID: approvalID, sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelPendingApproval(approvalID)
            }
        }
    }

    private func emitPendingApprovalIfActive(
        _ approval: RemoteChatApproval,
        approvalID: UUID,
        sessionID: UUID,
        turnID: UUID,
        turnWireID: String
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
        guard var state = sessions[sessionID],
            let idx = state.messages.firstIndex(where: { $0.id == messageID })
        else { return }
        let cur = state.messages[idx]
        var list = cur.pendingApprovals ?? []
        if !list.contains(where: { $0.id == approval.id }) {
            list.append(approval)
        }
        state.messages[idx] = RemoteChatMessage(
            id: cur.id, role: cur.role, text: cur.text, timestamp: cur.timestamp,
            isStreaming: cur.isStreaming, routeLabel: cur.routeLabel, errorMessage: cur.errorMessage,
            wasStopped: cur.wasStopped, memoryReceipts: cur.memoryReceipts,
            pendingApprovals: list, actionReceipts: cur.actionReceipts)
        sessions[sessionID] = state
    }

    private func removePendingApproval(approvalID: UUID, sessionID: UUID, messageID: UUID) {
        guard var state = sessions[sessionID],
            let idx = state.messages.firstIndex(where: { $0.id == messageID })
        else { return }
        let cur = state.messages[idx]
        let remaining = (cur.pendingApprovals ?? []).filter { $0.id != approvalID }
        state.messages[idx] = RemoteChatMessage(
            id: cur.id, role: cur.role, text: cur.text, timestamp: cur.timestamp,
            isStreaming: cur.isStreaming, routeLabel: cur.routeLabel, errorMessage: cur.errorMessage,
            wasStopped: cur.wasStopped, memoryReceipts: cur.memoryReceipts,
            pendingApprovals: remaining.isEmpty ? nil : remaining, actionReceipts: cur.actionReceipts)
        sessions[sessionID] = state
    }

    private func nextSequence(for sessionID: UUID, turnID: UUID?) -> Int? {
        guard let turnID, var state = sessions[sessionID], state.activeTurnID == turnID else { return nil }
        state.nextSequence += 1
        sessions[sessionID] = state
        return state.nextSequence
    }

    private func emit(_ event: RemoteAgentStreamEvent, sessionID: UUID, turnID: UUID, turnWireID: String) async {
        let sequence = nextSequence(for: sessionID, turnID: turnID)
        await broadcast(event, sessionID: sessionID, turnWireID: turnWireID, sequence: sequence)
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
        sessionID: UUID,
        messageID: UUID,
        text: String,
        isStreaming: Bool,
        errorMessage: String? = nil
    ) {
        guard var state = sessions[sessionID] else { return }
        if let idx = state.messages.firstIndex(where: { $0.id == messageID }) {
            let cur = state.messages[idx]
            state.messages[idx] = RemoteChatMessage(
                id: cur.id, role: "assistant", text: text, timestamp: cur.timestamp,
                isStreaming: isStreaming, routeLabel: cur.routeLabel, errorMessage: errorMessage)
        }
        state.summary = RemoteChatSessionSummary(
            id: state.summary.id, title: state.summary.title, spaceName: state.summary.spaceName,
            preview: String(text.prefix(160)), modelLabel: state.summary.modelLabel,
            workspaceName: state.summary.workspaceName, workspacePath: state.summary.workspacePath,
            updatedAt: Date(), isRunning: isStreaming, messageCount: state.messages.count)
        sessions[sessionID] = state
    }

    private func duplicateSessionDetail(sessionID: UUID?, clientTurnID: String?) -> RemoteChatSessionDetail? {
        guard let sessionID,
            let clientTurnID,
            let existing = sessions[sessionID],
            existing.activeTurnWireID == clientTurnID || existing.seenClientTurnIDs.contains(clientTurnID)
        else { return nil }
        return RemoteChatSessionDetail(session: existing.summary, messages: existing.messages).boundedForTransport()
    }

    private static func recordClientTurnID(_ clientTurnID: String?, in state: inout SessionState) {
        guard let clientTurnID else { return }
        if !state.seenClientTurnIDs.contains(clientTurnID) {
            state.seenClientTurnIDs.append(clientTurnID)
            if state.seenClientTurnIDs.count > maxSeenTurnIDsPerSession {
                state.seenClientTurnIDs.removeFirst(state.seenClientTurnIDs.count - maxSeenTurnIDsPerSession)
            }
        }
    }

    private func pruneSessionsIfNeeded() async {
        guard sessions.count > Self.maxStoredSessions else { return }
        let sortedIdle = sessions.values
            .filter { !$0.summary.isRunning && $0.activeTurnID == nil }
            .sorted { $0.summary.updatedAt < $1.summary.updatedAt }
        let excess = sessions.count - Self.maxStoredSessions
        var evictedTransports: [any HarnessTransport] = []
        for victim in sortedIdle.prefix(excess) {
            if let removed = sessions.removeValue(forKey: victim.summary.id),
                let transport = removed.transport
            {
                evictedTransports.append(transport)
            }
        }
        for transport in evictedTransports {
            await transport.stop()
        }
    }

    private func canAcceptTurn(for sessionID: UUID?) -> Bool {
        let activeOtherTurns = sessions.values.filter {
            $0.activeTurnID != nil && $0.summary.id != sessionID
        }.count
        return activeOtherTurns < Self.maxConcurrentTurns
    }

    private static func trimMessagesIfNeeded(in state: inout SessionState) {
        guard state.messages.count > maxMessagesPerSession else { return }
        state.messages.removeFirst(state.messages.count - maxMessagesPerSession)
    }

    private static func validatedWorkspaceDirectory(_ rawPath: String) -> String? {
        guard !rawPath.contains("\0") else { return nil }
        let expanded = (rawPath as NSString).expandingTildeInPath
        let canonical = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.path
        let segments = canonical.split(separator: "/").map(String.init)
        let isHidden = segments.contains { $0.hasPrefix(".") }
        let systemRoots = [
            "/System", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev", "/Library",
            "/var/db", "/private/var/db", "/cores", "/Applications",
        ]
        let sharedRoots: Set<String> = [
            "/private", "/private/var", "/private/tmp", "/private/var/folders", "/tmp", "/var",
            "/Volumes", "/Users",
        ]
        let isSystem = systemRoots.contains { isInside(canonical, root: $0) }
        let isOhmRuntimeTemp =
            (isInside(canonical, root: "/tmp") || isInside(canonical, root: "/private/tmp")
                || isInside(canonical, root: "/var/folders") || isInside(canonical, root: "/private/var/folders"))
            && segments.contains { seg in
                let lower = seg.lowercased()
                return lower.hasPrefix("ohm-claude-mcp-") || lower.hasPrefix("ohm-codex-")
                    || lower.hasPrefix("ohm-run-") || (lower.hasPrefix("o-") && lower.count >= 35)
            }
        guard canonical.hasPrefix("/"),
            canonical != "/",
            !isHidden,
            !isSystem,
            !isOhmRuntimeTemp,
            !sharedRoots.contains(canonical),
            !isInside(home, root: canonical),
            !isInside(canonical, root: home + "/Library")
        else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return canonical
    }

    private static func isInside(_ path: String, root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    private func pickHarness(from harnesses: [DiscoveredHarness], defaultProviderID: String?) -> DiscoveredHarness? {
        if let defaultProviderID,
            let preferred = harnesses.first(where: { $0.providerID == defaultProviderID })
        {
            return preferred
        }
        for kind in [HarnessKind.claudeCode, .codex, .acp] {
            if let hit = harnesses.first(where: { $0.harnessKind == kind }) { return hit }
        }
        return nil
    }
}

// MARK: - Local Control Socket for `ohm devices` CLI Delegation

private actor DaemonLocalControlServer {
    enum ControlError: LocalizedError {
        case socketCreationFailed(Int32)
        case pathTooLong
        case bindFailed(Int32)
        case listenFailed(Int32)

        var errorDescription: String? {
            switch self {
            case .socketCreationFailed(let e): return "socket() failed (errno \(e))"
            case .pathTooLong: return "control socket path exceeds sun_path limit"
            case .bindFailed(let e): return "bind() failed (errno \(e))"
            case .listenFailed(let e): return "listen() failed (errno \(e))"
            }
        }
    }

    private static let maxControlLineBytes = 256 * 1024
    private static let clientIOTimeoutSeconds = 10
    private static let dialHandshakeTimeout: Duration = .seconds(8)

    private let state: OhmDaemonState
    private let identity: DeviceIdentity
    private let server: DeviceLinkHostServer
    private let socketURL: URL
    private var acceptSource: DispatchSourceRead?
    private let clientState = Mutex<(stopped: Bool, fds: Set<Int32>)>((false, []))
    private let queue = DispatchQueue(label: "app.ohm.ohmd.control", attributes: .concurrent)

    init(state: OhmDaemonState, identity: DeviceIdentity, server: DeviceLinkHostServer, socketURL: URL) {
        self.state = state
        self.identity = identity
        self.server = server
        self.socketURL = socketURL
    }

    func start() throws {
        let dir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError.socketCreationFailed(errno) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketURL.path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            throw ControlError.pathTooLong
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<bytes.count { buf[i] = UInt8(bitPattern: bytes[i]) }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let err = errno
            close(fd)
            throw ControlError.bindFailed(err)
        }
        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            throw ControlError.listenFailed(err)
        }
        chmod(socketURL.path, 0o600)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            let clientFD = accept(fd, nil, nil)
            guard clientFD >= 0 else { return }
            _ = fcntl(clientFD, F_SETNOSIGPIPE, 1)
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(clientFD, &uid, &gid) == 0, uid == geteuid() else {
                close(clientFD)
                return
            }
            let flags = fcntl(clientFD, F_GETFL, 0)
            guard flags >= 0, fcntl(clientFD, F_SETFL, flags | O_NONBLOCK) == 0 else {
                close(clientFD)
                return
            }
            guard let self, self.registerClientFD(clientFD) else {
                close(clientFD)
                return
            }
            self.queue.async {
                self.handleClientOffActor(fd: clientFD)
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        acceptSource = source
        source.resume()
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        clientState.withLock { state in
            state.stopped = true
            for fd in state.fds {
                Darwin.shutdown(fd, SHUT_RDWR)
            }
        }
        unlink(socketURL.path)
    }

    nonisolated private func registerClientFD(_ fd: Int32) -> Bool {
        clientState.withLock { state in
            guard !state.stopped else { return false }
            state.fds.insert(fd)
            return true
        }
    }

    nonisolated private func closeClientFD(_ fd: Int32) {
        let shouldClose = clientState.withLock { state in
            state.fds.remove(fd) != nil
        }
        if shouldClose {
            Darwin.close(fd)
        }
    }

    nonisolated private func isStopped() -> Bool {
        clientState.withLock { $0.stopped }
    }

    nonisolated private func handleClientOffActor(fd: Int32) {
        let ioBudget = Duration.seconds(Self.clientIOTimeoutSeconds)
        let readStart = ContinuousClock.now
        let readDeadline = readStart + ioBudget
        guard !isStopped(),
            let line = Self.readLineBounded(
                fd: fd,
                maxBytes: Self.maxControlLineBytes,
                deadline: readDeadline,
                isStopped: { self.isStopped() }
            )
        else {
            closeClientFD(fd)
            return
        }
        let remainingWriteBudget = ioBudget - readStart.duration(to: .now)
        guard remainingWriteBudget > .zero else {
            closeClientFD(fd)
            return
        }
        Task {
            guard let data = await self.dispatchLine(line) else {
                self.closeClientFD(fd)
                return
            }
            self.queue.async {
                defer { self.closeClientFD(fd) }
                guard !self.isStopped() else { return }
                let writeDeadline = ContinuousClock.now + remainingWriteBudget
                _ = Self.writeAll(fd: fd, data: data, deadline: writeDeadline, isStopped: { self.isStopped() })
            }
        }
    }

    private func dispatchLine(_ line: String) async -> Data? {
        guard let req = OhmJSON.parseObject(line),
            let action = req["action"] as? String
        else { return nil }
        let reply = await dispatch(action: action, params: req)
        return Data((OhmJSON.string(reply) + "\n").utf8)
    }

    private static func remainingMilliseconds(until deadline: ContinuousClock.Instant) -> Int32? {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return nil }
        let (seconds, attoseconds) = remaining.components
        let clampedSeconds = min(seconds, Int64(Int32.max / 1000))
        let ms = clampedSeconds * 1000 + (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
        return Int32(clamping: max(1, ms))
    }

    private static func readLineBounded(
        fd: Int32,
        maxBytes: Int,
        deadline: ContinuousClock.Instant,
        isStopped: () -> Bool
    ) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            guard !isStopped(), let timeoutMs = remainingMilliseconds(until: deadline) else { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, timeoutMs)
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if ready == 0 { return nil }
            guard !isStopped() else { return nil }
            let readable = (pfd.revents & Int16(POLLIN | POLLHUP)) != 0
            if !readable { return nil }
            guard remainingMilliseconds(until: deadline) != nil else { return nil }
            let remaining = maxBytes - data.count + 1
            let toRead = min(buffer.count, remaining)
            let n = buffer.withUnsafeMutableBytes { rawBuf in
                Darwin.read(fd, rawBuf.baseAddress!, toRead)
            }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return nil
            }
            if n == 0 {
                return data.isEmpty ? nil : String(data: data, encoding: .utf8)
            }
            if let newlineIndex = buffer[..<n].firstIndex(of: 0x0A) {
                guard data.count + newlineIndex <= maxBytes else { return nil }
                data.append(contentsOf: buffer[..<newlineIndex])
                return String(data: data, encoding: .utf8)
            }
            if data.count + n > maxBytes {
                return nil
            }
            data.append(contentsOf: buffer[..<n])
            guard remainingMilliseconds(until: deadline) != nil else { return nil }
        }
    }

    private static func writeAll(
        fd: Int32,
        data: Data,
        deadline: ContinuousClock.Instant,
        isStopped: () -> Bool
    ) -> Bool {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                guard !isStopped(), let timeoutMs = remainingMilliseconds(until: deadline) else { return false }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = Darwin.poll(&pfd, 1, timeoutMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if ready == 0 { return false }
                guard !isStopped() else { return false }
                if (pfd.revents & Int16(POLLOUT)) == 0 {
                    if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 { return false }
                    continue
                }
                guard remainingMilliseconds(until: deadline) != nil else { return false }
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n < 0 {
                    if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                    return false
                }
                if n == 0 { return false }
                sent += n
            }
            return true
        }
    }

    private func dispatch(action: String, params: [String: Any]) async -> [String: Any] {
        switch action {
        case "status":
            return ["ok": true, "host": identity.name, "fingerprint": identity.shortFingerprint, "pid": Int(getpid())]
        case "pair":
            let routes = [LinkRoute(kind: .bonjourLAN, endpoint: identity.name, serviceName: identity.name)]
            let invite = await server.startPairingCeremony(routes: routes)
            return [
                "ok": true,
                "code": invite.formattedCode,
                "url": invite.toUniversalURL()?.absoluteString ?? "",
            ]
        case "tabs", "open", "send", "steer", "stop":
            guard let targetName = params["device"] as? String else {
                return ["ok": false, "error": "Missing device name or ID"]
            }
            let devices = await state.pairedDevices()
            guard
                let peer = devices.first(where: {
                    $0.id.uuidString.caseInsensitiveCompare(targetName) == .orderedSame
                        || $0.name.localizedCaseInsensitiveCompare(targetName) == .orderedSame
                })
            else {
                return ["ok": false, "error": "No paired device matching '\(targetName)'"]
            }
            do {
                let client = try await dialPeer(peer)
                defer { Task { await client.close() } }
                switch action {
                case "tabs":
                    let tabs = try await client.listShareableTabs()
                    return ["ok": true, "tabs": OhmJSON.object(tabs)]
                case "open":
                    guard let url = params["url"] as? String else { return ["ok": false, "error": "Missing url"] }
                    try await client.sendTab(urlString: url, title: nil)
                    return ["ok": true]
                case "send", "steer":
                    guard let prompt = params["prompt"] as? String else {
                        return ["ok": false, "error": "Missing prompt"]
                    }
                    var sessionID: UUID?
                    if let rawSession = params["sessionID"] as? String {
                        guard let parsed = UUID(uuidString: rawSession) else {
                            return ["ok": false, "error": "Invalid session ID '\(rawSession)'"]
                        }
                        sessionID = parsed
                    }
                    let cwd = params["cwd"] as? String
                    let detail = try await client.sendChatMessage(
                        RemoteChatSendRequest(
                            sessionID: sessionID, prompt: prompt, steer: action == "steer", workspacePath: cwd))
                    return ["ok": true, "session": OhmJSON.object(detail)]
                case "stop":
                    guard let rawSession = params["sessionID"] as? String, let sessionID = UUID(uuidString: rawSession)
                    else {
                        return ["ok": false, "error": "Missing or invalid sessionID"]
                    }
                    let stopped = try await client.stopChatSession(sessionID)
                    return ["ok": stopped]
                default:
                    return ["ok": false, "error": "Unknown action"]
                }
            } catch {
                return ["ok": false, "error": error.localizedDescription]
            }
        default:
            return ["ok": false, "error": "Unknown action '\(action)'"]
        }
    }

    private func dialPeer(_ device: LinkedDevice) async throws -> DeviceLinkClient {
        let lan = LANLinkTransport(localDeviceID: identity.deviceID)
        let direct = DirectURLLinkTransport()
        let routes =
            device.routes.isEmpty
            ? [LinkRoute(kind: .bonjourLAN, endpoint: device.name, serviceName: device.name)]
            : device.routes
        var lastError: Error = DeviceLinkError.transportClosed
        for route in routes {
            do {
                let channel = try await dialRoute(
                    route,
                    expectedFingerprint: device.publicKeyFingerprint,
                    lan: lan,
                    direct: direct
                )
                let session = LinkSession(channel: channel, grantedScope: device.grantedScope)
                await session.start()
                return DeviceLinkClient(session: session)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func dialRoute(
        _ route: LinkRoute,
        expectedFingerprint: String,
        lan: LANLinkTransport,
        direct: DirectURLLinkTransport
    ) async throws -> SecureChannel {
        let localIdentity = identity
        let state = Mutex<(pipe: (any LinkPipe)?, finished: Bool)>((nil, false))
        do {
            return try await withThrowingTaskGroup(of: SecureChannel.self) { group in
                group.addTask {
                    let pipe: any LinkPipe =
                        route.kind == .bonjourLAN
                        ? try await lan.dial(route)
                        : try await direct.dial(route)
                    let alreadyFinished = state.withLock { s -> Bool in
                        if s.finished { return true }
                        s.pipe = pipe
                        return false
                    }
                    if alreadyFinished || Task.isCancelled {
                        await pipe.close()
                        throw CancellationError()
                    }
                    let channel = try await SecureChannel.establish(
                        over: pipe,
                        localIdentity: localIdentity,
                        isInitiator: true,
                        expectedPeerFingerprint: expectedFingerprint
                    )
                    let didWin = state.withLock { s -> Bool in
                        if s.finished { return false }
                        s.finished = true
                        return true
                    }
                    if !didWin {
                        await pipe.close()
                        throw CancellationError()
                    }
                    return channel
                }
                group.addTask {
                    try await Task.sleep(for: Self.dialHandshakeTimeout)
                    let pipeToClose = state.withLock { s -> (any LinkPipe)? in
                        guard !s.finished else { return nil }
                        s.finished = true
                        let pipe = s.pipe
                        s.pipe = nil
                        return pipe
                    }
                    if let pipeToClose {
                        await pipeToClose.close()
                    }
                    throw DeviceLinkError.timeout
                }
                guard let channel = try await group.next() else {
                    throw DeviceLinkError.transportClosed
                }
                group.cancelAll()
                return channel
            }
        } catch {
            let pipeToClose = state.withLock { s -> (any LinkPipe)? in
                s.finished = true
                let pipe = s.pipe
                s.pipe = nil
                return pipe
            }
            if let pipeToClose {
                await pipeToClose.close()
            }
            throw error
        }
    }
}
