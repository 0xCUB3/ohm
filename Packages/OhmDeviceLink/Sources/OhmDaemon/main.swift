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
            lookupTrustDial: { .ask },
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
                        providerSettings.snapshot(forceRefresh: forceRefresh)
                    }.value
                },
                onUpdateProviderSettings: { patch, _ in
                    do {
                        let updated = try await Task.detached(priority: .userInitiated) {
                            try providerSettings.applyOrThrow(patch)
                        }.value
                        if let providerID = patch.providerID,
                            patch.customBinaryPath != nil || patch.customArguments != nil || patch.authMethod != nil
                                || patch.apiKey != nil || patch.homePath != nil || patch.gcpProject != nil
                                || patch.gcpLocation != nil || patch.resetProvider == true || patch.isEnabled == false
                        {
                            ProviderAuthController.recordCredentialChange(for: providerID)
                            await runner.invalidateProvider(providerID)
                        }
                        return updated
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

        await controlServer.stop()
        await runner.shutdown()
        await server.stopHosting()
        SubprocessLifecycle.terminateAllTrackedProcessGroupsSynchronously()
    }

    // MARK: - Live Ohm.app Bridge

    private static func fetchLiveAppTabs() -> [ShareableTab] {
        let client = OhmSocketClient(timeoutSeconds: 3)
        guard let json = try? client.callTool("browser_tabs"),
            let tabs = try? JSONDecoder().decode([AgentTabSummary].self, from: Data(json.utf8))
        else { return [] }
        return
            tabs
            .filter { !$0.isPrivate }
            .map { tab in
                ShareableTab(
                    id: tab.id,
                    spaceName: tab.spaceName ?? "",
                    title: tab.title,
                    urlString: tab.urlString,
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
    private let deviceLinkDir: URL
    private let pairedURL: URL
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
        devices = Self.readPaired(from: pairedURL)
        devices.removeAll { $0.id == device.id || $0.publicKeyFingerprint == device.publicKeyFingerprint }
        devices.insert(device, at: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(devices) {
            try? FileManager.default.createDirectory(at: deviceLinkDir, withIntermediateDirectories: true)
            chmod(deviceLinkDir.path, 0o700)
            try? data.write(to: pairedURL, options: .atomic)
            chmod(pairedURL.path, 0o600)
        }
    }

    private static func readPaired(from url: URL) -> [LinkedDevice] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([LinkedDevice].self, from: data)) ?? []
    }
}

// MARK: - Headless On-Demand Agent Runner

private actor HeadlessAgentRunner {
    private static let maxStoredSessions = 50

    private struct SessionState {
        var summary: RemoteChatSessionSummary
        var messages: [RemoteChatMessage]
        var activeTurnID: UUID?
        var activeTurnWireID: String?
        var nextSequence = 0
        var task: Task<Void, Never>?
        var providerID: String?
        var runtimeFingerprint: HarnessRuntimeFingerprint?
        var transport: (any HarnessTransport)?
    }

    private struct PendingApproval {
        let sessionID: UUID
        let turnID: UUID
        let messageID: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private let server: DeviceLinkHostServer
    private let providerSettings: LocalProviderSettingsService
    private var sessions: [UUID: SessionState] = [:]
    private var pendingApprovals: [UUID: PendingApproval] = [:]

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
        return RemoteChatSessionDetail(session: state.summary, messages: state.messages)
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
        guard let entry = pendingApprovals.removeValue(forKey: decision.approvalID) else { return false }
        removePendingApproval(
            approvalID: decision.approvalID, sessionID: entry.sessionID, messageID: entry.messageID)
        entry.continuation.resume(returning: decision.approved)
        return true
    }

    func send(_ request: RemoteChatSendRequest) async -> RemoteChatSessionDetail? {
        let settingsService = providerSettings
        let (config, enabled) = await Task.detached(priority: .userInitiated) {
            (settingsService.loadConfig(), settingsService.enabledHarnesses())
        }.value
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
        } else {
            validatedWorkspace = request.sessionID.flatMap { sessions[$0]?.summary.workspacePath }
        }

        let sessionID = request.sessionID ?? UUID()
        let turnID = UUID()
        let turnWireID: String = {
            if let raw = request.turnID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
            return turnID.uuidString
        }()
        let assistantMessageID = UUID()
        let now = Date()

        // Always stop any prior active turn cleanly and deny its approvals before starting its replacement.
        if let existing = sessions[sessionID], existing.activeTurnID != nil {
            denyPendingApprovals(sessionID: sessionID, turnID: existing.activeTurnID)
            existing.task?.cancel()
            if let oldTransport = existing.transport {
                await oldTransport.stop()
            }
        }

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

        state.messages.append(RemoteChatMessage(id: UUID(), role: "user", text: request.prompt, timestamp: now))
        state.messages.append(
            RemoteChatMessage(
                id: assistantMessageID, role: "assistant", text: "", timestamp: now, isStreaming: true,
                routeLabel: selected.displayName))
        state.summary = RemoteChatSessionSummary(
            id: sessionID,
            title: state.summary.title,
            spaceName: state.summary.spaceName,
            preview: state.summary.preview,
            modelLabel: selected.displayName,
            workspaceName: validatedWorkspace.map { URL(fileURLWithPath: $0).lastPathComponent },
            workspacePath: validatedWorkspace,
            updatedAt: now,
            isRunning: true,
            messageCount: state.messages.count
        )

        let ohmPath = URL(fileURLWithPath: OhmCLIArgParser.currentExecutablePath())
            .deletingLastPathComponent()
            .appendingPathComponent("ohm")
            .path
        let transport: any HarnessTransport
        let switchedProvider = state.transport != nil && state.providerID != selected.providerID
        if let kept = state.transport,
            state.providerID == selected.providerID,
            state.runtimeFingerprint == nextFingerprint
        {
            transport = kept
        } else {
            if let old = state.transport { await old.stop() }
            transport = selected.makeTransport(ohmBinaryPath: ohmPath)
        }
        var effectivePrompt = request.prompt
        if switchedProvider {
            let priorMessages = state.messages.dropLast(2).map { msg in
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
        state.activeTurnID = turnID
        state.activeTurnWireID = turnWireID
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
        pruneSessionsIfNeeded()
        return RemoteChatSessionDetail(session: state.summary, messages: state.messages)
    }

    func stop(_ id: UUID) async -> Bool {
        guard var state = sessions[id] else { return false }
        let stoppedTurnID = state.activeTurnID
        let stoppedTurnWireID = state.activeTurnWireID
        let sequence = nextSequence(for: id, turnID: stoppedTurnID)
        denyPendingApprovals(sessionID: id, turnID: stoppedTurnID)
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
            preview: state.messages.last?.text ?? "", modelLabel: state.summary.modelLabel,
            workspaceName: state.summary.workspaceName, workspacePath: state.summary.workspacePath,
            updatedAt: Date(), isRunning: false, messageCount: state.messages.count)
        sessions[id] = state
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
            trustDialMode: .ask,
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
            case .approvalRequired(let approval):
                let wire = RemoteChatApproval(
                    id: approval.requestID, summary: approval.actionSummary, site: approval.domain,
                    toolName: approval.toolName)
                appendPendingApproval(wire, sessionID: sessionID, messageID: assistantMessageID)
                await emit(.approvalRequired(wire), sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
            case .usage:
                break
            case .completed(let finalText):
                let text = finalText.isEmpty ? accumulated : finalText
                updateAssistant(sessionID: sessionID, messageID: assistantMessageID, text: text, isStreaming: false)
                await emit(.completed(finalText: text), sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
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
            id: approvalID, summary: request.actionSummary, site: request.domain, toolName: request.toolName)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, self.sessions[sessionID]?.activeTurnID == turnID else {
                    continuation.resume(returning: false)
                    return
                }
                self.pendingApprovals[approvalID] = PendingApproval(
                    sessionID: sessionID, turnID: turnID, messageID: messageID, continuation: continuation)
                self.appendPendingApproval(wire, sessionID: sessionID, messageID: messageID)
                Task {
                    await self.emit(
                        .approvalRequired(wire), sessionID: sessionID, turnID: turnID, turnWireID: turnWireID)
                }
            }
        } onCancel: {
            Task { await self.cancelPendingApproval(approvalID: approvalID) }
        }
    }

    private func cancelPendingApproval(approvalID: UUID) {
        guard let entry = pendingApprovals.removeValue(forKey: approvalID) else { return }
        removePendingApproval(
            approvalID: approvalID, sessionID: entry.sessionID, messageID: entry.messageID)
        entry.continuation.resume(returning: false)
    }

    private func denyPendingApprovals(sessionID: UUID, turnID: UUID?) {
        let matchingIDs = pendingApprovals.compactMap { id, entry in
            entry.sessionID == sessionID && (turnID == nil || entry.turnID == turnID) ? id : nil
        }
        for id in matchingIDs {
            cancelPendingApproval(approvalID: id)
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

    private func pruneSessionsIfNeeded() {
        guard sessions.count > Self.maxStoredSessions else { return }
        let sortedIdle = sessions.values
            .filter { !$0.summary.isRunning }
            .sorted { $0.summary.updatedAt < $1.summary.updatedAt }
        let excess = sessions.count - Self.maxStoredSessions
        for victim in sortedIdle.prefix(excess) {
            sessions.removeValue(forKey: victim.summary.id)
        }
    }

    private static func validatedWorkspaceDirectory(_ rawPath: String) -> String? {
        let expanded = (rawPath as NSString).expandingTildeInPath
        let canonical = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath().path
        guard canonical != "/" else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return canonical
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

    private let state: OhmDaemonState
    private let identity: DeviceIdentity
    private let server: DeviceLinkHostServer
    private let socketURL: URL
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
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
        serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            let clientFD = accept(fd, nil, nil)
            guard clientFD >= 0 else { return }
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(clientFD, &uid, &gid) == 0, uid == geteuid() else {
                close(clientFD)
                return
            }
            Task { await self?.handleClient(fd: clientFD) }
        }
        acceptSource = source
        source.resume()
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        unlink(socketURL.path)
    }

    private func handleClient(fd: Int32) async {
        defer { close(fd) }
        guard let line = OhmMCPStdioBridge.readLineFromFD(fd),
            let req = OhmJSON.parseObject(line),
            let action = req["action"] as? String
        else { return }
        let reply = await dispatch(action: action, params: req)
        let data = Data((OhmJSON.string(reply) + "\n").utf8)
        _ = OhmMCPStdioBridge.writeAll(fd: fd, data: data)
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
                let pipe: any LinkPipe =
                    route.kind == .bonjourLAN
                    ? try await lan.dial(route)
                    : try await direct.dial(route)
                let channel = try await SecureChannel.establish(
                    over: pipe,
                    localIdentity: identity,
                    isInitiator: true,
                    expectedPeerFingerprint: device.publicKeyFingerprint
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
}
