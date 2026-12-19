import Darwin
import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost

/// Headless Swift daemon (`ohmd`) for Ohm native multi-Mac support.
/// Hosts `DeviceLinkHostServer` (Bonjour LAN + Tailscale route advertisement) and spawns
/// on-demand CLI harnesses (`claude`, `codex`, `acp`) only while a turn is active (~10-15 MB idle RSS).
/// Bridges live tab requests to `Ohm.app` via `OhmSocketClient` when Ohm is running.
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

        let state = OhmDaemonState(hostNameOverride: hostNameOverride)
        let identity = await state.loadOrCreateIdentity()
        let server = DeviceLinkHostServer(
            identity: identity,
            transport: LANLinkTransport(localDeviceID: identity.deviceID),
            lookupPeer: { fingerprint in await state.device(fingerprint: fingerprint) },
            lookupTrustDial: { .ask },
            onPeerPaired: { device in await state.remember(device) }
        )

        let runner = HeadlessAgentRunner(server: server)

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
                onRunRemoteAsk: { request, _ in await runner.runOneShot(request) }
            )
        )

        await server.register(
            ApprovalsLinkCapability { decision, _ in
                await runner.answerApproval(decision)
            }
        )

        await server.startHosting()

        let controlServer = DaemonLocalControlServer(state: state, identity: identity)
        try? await controlServer.start()

        fputs("ohmd: hosting '\(identity.name)' (fp: \(identity.shortFingerprint))\n", stderr)

        if printInvite {
            var routes = [LinkRoute(kind: .bonjourLAN, endpoint: identity.name, serviceName: identity.name)]
            if let ts = await TailscaleRouteProbe.detectTailscaleRoute() {
                routes.append(ts)
            }
            let invite = await server.startPairingCeremony(routes: routes)
            print("Pairing code: \(invite.formattedCode)")
            if let url = invite.toUniversalURL() {
                print("Invite link:  \(url.absoluteString)")
            }
            fflush(stdout)
        }

        // Run until SIGTERM or SIGINT, cleaning up child processes and control socket on exit.
        let stopStream = AsyncStream<Void> { continuation in
            signal(SIGTERM, SIG_IGN)
            signal(SIGINT, SIG_IGN)
            let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
            let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
            sigterm.setEventHandler {
                continuation.yield()
                continuation.finish()
            }
            sigint.setEventHandler {
                continuation.yield()
                continuation.finish()
            }
            sigterm.resume()
            sigint.resume()
        }
        for await _ in stopStream { break }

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
    private struct StoredIdentity: Codable {
        let deviceID: UUID
        let name: String
        let kind: DeviceKind
        let privateKeyBase64: String
    }

    private let hostNameOverride: String?
    private let deviceLinkDir: URL
    private let pairedURL: URL
    private let identityURL: URL
    private var devices: [LinkedDevice] = []

    init(hostNameOverride: String?) {
        self.hostNameOverride = hostNameOverride
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        self.deviceLinkDir = appSupport.appendingPathComponent("Ohm/DeviceLink", isDirectory: true)
        self.pairedURL = deviceLinkDir.appendingPathComponent("paired.json")
        self.identityURL = deviceLinkDir.appendingPathComponent("daemon-identity.json")
        self.devices = Self.readPaired(from: pairedURL)
    }

    func loadOrCreateIdentity() -> DeviceIdentity {
        try? FileManager.default.createDirectory(at: deviceLinkDir, withIntermediateDirectories: true)
        chmod(deviceLinkDir.path, 0o700)
        if let data = try? Data(contentsOf: identityURL),
            let stored = try? JSONDecoder().decode(StoredIdentity.self, from: data),
            let keyData = Data(base64Encoded: stored.privateKeyBase64),
            let restored = DeviceIdentity(
                deviceID: stored.deviceID,
                name: hostNameOverride ?? stored.name,
                kind: stored.kind,
                signingKeyData: keyData
            )
        {
            return restored
        }
        let hostName = hostNameOverride ?? Host.current().localizedName ?? "Mac"
        let fresh = DeviceIdentity(name: hostName, kind: .macBook)
        let record = StoredIdentity(
            deviceID: fresh.deviceID,
            name: fresh.name,
            kind: fresh.kind,
            privateKeyBase64: fresh.signingKeyData.base64EncodedString()
        )
        if let data = try? JSONEncoder().encode(record) {
            try? data.write(to: identityURL, options: .atomic)
            chmod(identityURL.path, 0o600)
        }
        return fresh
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
    private struct SessionState {
        var summary: RemoteChatSessionSummary
        var messages: [RemoteChatMessage]
        var task: Task<Void, Never>?
        var transport: (any HarnessTransport)?
    }

    private let server: DeviceLinkHostServer
    private var sessions: [UUID: SessionState] = [:]
    private var pendingApprovals: [UUID: CheckedContinuation<Bool, Never>] = [:]

    init(server: DeviceLinkHostServer) {
        self.server = server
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

    func runOneShot(_ req: RemoteAskRequest) -> RemoteAskResponse {
        let detail = send(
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

    func send(_ request: RemoteChatSendRequest) -> RemoteChatSessionDetail? {
        let report = HarnessDiscovery.scan(checkAuth: false)
        guard let selected = pickHarness(from: report) else { return nil }

        let sessionID = request.sessionID ?? UUID()
        let assistantMessageID = UUID()
        let now = Date()

        var state =
            sessions[sessionID]
            ?? SessionState(
                summary: RemoteChatSessionSummary(
                    id: sessionID,
                    title: String(request.prompt.prefix(64)),
                    spaceName: "Headless",
                    preview: "",
                    modelLabel: selected.displayName,
                    workspaceName: request.workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent },
                    workspacePath: request.workspacePath,
                    updatedAt: now,
                    isRunning: true,
                    messageCount: 0
                ),
                messages: []
            )

        if request.steer, let existing = state.task {
            existing.cancel()
            if let oldTransport = state.transport {
                Task { await oldTransport.stop() }
            }
        }

        let workspacePath = request.clearWorkspace ? nil : (request.workspacePath ?? state.summary.workspacePath)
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
            workspaceName: workspacePath.map { URL(fileURLWithPath: $0).lastPathComponent },
            workspacePath: workspacePath,
            updatedAt: now,
            isRunning: true,
            messageCount: state.messages.count
        )

        let transport = makeTransport(for: selected)
        state.transport = transport

        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.runTurn(
                sessionID: sessionID,
                assistantMessageID: assistantMessageID,
                prompt: request.prompt,
                workspacePath: workspacePath,
                transport: transport
            )
        }
        state.task = task
        sessions[sessionID] = state
        return RemoteChatSessionDetail(session: state.summary, messages: state.messages)
    }

    func stop(_ id: UUID) async -> Bool {
        guard var state = sessions[id] else { return false }
        state.task?.cancel()
        state.task = nil
        if let transport = state.transport {
            await transport.stop()
            state.transport = nil
        }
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
        await server.broadcastAgentEvent(.stopped, sessionID: id)
        return true
    }

    func answerApproval(_ decision: RemoteApprovalDecisionRequest) -> Bool {
        guard let cont = pendingApprovals.removeValue(forKey: decision.approvalID) else { return false }
        cont.resume(returning: decision.approved)
        return true
    }

    func shutdown() async {
        for (id, _) in sessions {
            _ = await stop(id)
        }
        for (_, cont) in pendingApprovals {
            cont.resume(returning: false)
        }
        pendingApprovals.removeAll()
    }

    // MARK: - Turn Execution

    private func runTurn(
        sessionID: UUID,
        assistantMessageID: UUID,
        prompt: String,
        workspacePath: String?,
        transport: any HarnessTransport
    ) async {
        let liveClient = OhmSocketClient()
        let liveSocket =
            OhmSocketClient.isOwnedLiveSocket(at: URL(fileURLWithPath: liveClient.socketPath))
            ? liveClient.socketPath : nil
        let cwd = workspacePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let req = HarnessRequest(
            sessionID: sessionID,
            prompt: prompt,
            workingDirectory: cwd,
            policyContext: AgentPolicyContext(trustDialMode: .ask),
            permissionMode: cwd != nil ? .fullAccess : .guardMode,
            mcpSocketPath: liveSocket,
            mcpNonce: liveSocket == nil ? nil : liveClient.resolvedNonce(),
            persistSession: true
        )

        var accumulated = ""
        for await event in await transport.start(request: req) {
            if Task.isCancelled { break }
            switch event {
            case .textDelta(let chunk):
                accumulated += chunk
                updateAssistant(
                    sessionID: sessionID, messageID: assistantMessageID, text: accumulated, isStreaming: true)
                await server.broadcastAgentEvent(.textDelta(chunk), sessionID: sessionID)
            case .reasoningDelta(let chunk):
                await server.broadcastAgentEvent(.reasoningDelta(chunk), sessionID: sessionID)
            case .modelResolved(let model):
                await server.broadcastAgentEvent(.modelResolved(model), sessionID: sessionID)
            case .toolCallStarted(let name, let callID):
                await server.broadcastAgentEvent(.toolCallStarted(id: callID, toolName: name), sessionID: sessionID)
            case .toolCallDetail(let callID, _, let target, _):
                if let target {
                    await server.broadcastAgentEvent(.toolCallDetail(id: callID, detail: target), sessionID: sessionID)
                }
            case .toolCallFinished(_, let callID, let isError):
                await server.broadcastAgentEvent(.toolCallFinished(id: callID, isError: isError), sessionID: sessionID)
            case .approvalRequired(let approval):
                let wire = RemoteChatApproval(
                    id: approval.requestID, summary: approval.actionSummary, site: approval.domain,
                    toolName: approval.toolName)
                await server.broadcastAgentEvent(.approvalRequired(wire), sessionID: sessionID)
            case .usage:
                break
            case .completed(let finalText):
                let text = finalText.isEmpty ? accumulated : finalText
                updateAssistant(sessionID: sessionID, messageID: assistantMessageID, text: text, isStreaming: false)
                await server.broadcastAgentEvent(.completed(finalText: text), sessionID: sessionID)
            case .failed(let message):
                updateAssistant(
                    sessionID: sessionID, messageID: assistantMessageID, text: accumulated, isStreaming: false,
                    errorMessage: message)
                await server.broadcastAgentEvent(.failed(message: message), sessionID: sessionID)
            }
        }
        await transport.stop()
        sessions[sessionID]?.transport = nil
        sessions[sessionID]?.task = nil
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

    private func pickHarness(from report: HarnessDiscoveryReport) -> DiscoveredHarness? {
        for kind in [HarnessKind.claudeCode, .codex, .acp] {
            if let hit = report.harnesses.first(where: { $0.harnessKind == kind }) { return hit }
        }
        return nil
    }

    private func makeTransport(for harness: DiscoveredHarness) -> any HarnessTransport {
        let ohmPath = OhmCLIArgParser.currentExecutablePath()
            .replacingOccurrences(of: "/ohmd", with: "/ohm")
        switch harness.harnessKind {
        case .claudeCode:
            return ClaudeCodeHarness(executablePath: harness.executablePath, ohmBinaryPath: ohmPath)
        case .codex:
            return CodexHarness(executablePath: harness.executablePath, ohmBinaryPath: ohmPath)
        case .acp, .foundationModels, .swiftLite:
            return ACPHarness(
                executablePath: harness.executablePath,
                arguments: harness.acpArguments,
                displayName: harness.displayName,
                ohmExecutablePath: ohmPath
            )
        }
    }
}

// MARK: - Local Control Socket for `ohm devices` CLI Delegation

private actor DaemonLocalControlServer {
    private let state: OhmDaemonState
    private let identity: DeviceIdentity
    private let socketURL: URL
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private let queue = DispatchQueue(label: "app.ohm.ohmd.control", attributes: .concurrent)

    init(state: OhmDaemonState, identity: DeviceIdentity) {
        self.state = state
        self.identity = identity
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        self.socketURL = appSupport.appendingPathComponent("Ohm/run/ohmd.sock")
    }

    func start() throws {
        let dir = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        chmod(dir.path, 0o700)
        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketURL.path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<bytes.count { buf[i] = UInt8(bitPattern: bytes[i]) }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            return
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
        case "tabs", "open", "send", "steer":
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
                    let sessionID = (params["sessionID"] as? String).flatMap(UUID.init(uuidString:))
                    let cwd = params["cwd"] as? String
                    let detail = try await client.sendChatMessage(
                        RemoteChatSendRequest(
                            sessionID: sessionID, prompt: prompt, steer: action == "steer", workspacePath: cwd))
                    return ["ok": true, "session": OhmJSON.object(detail)]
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
