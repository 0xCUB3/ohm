import Foundation
import OhmAgentRuntime
import OhmCore
import OhmMemory

/// Lets the `ohm` command line tool, and the agents that run it, reach the
/// running Ohm while the person allows it in Settings. The tool connects to a
/// Unix socket in a folder only the person's account can open, with a key kept
/// beside it. Until the command line is on, none of it exists.
///
/// Each connection gets a browser bridge, a dispatcher and a script
/// environment of its own, so one agent's tabs, refs and limits never reach
/// another, and what it held is let go of when it hangs up. None can use the
/// workspace tools. The person's Trust Dial and trusted sites answer what they
/// allow; everything else asks in a dialog.
@MainActor
final class OhmMacExternalAgentHost {
    // MARK: - Types

    /// One connection, from its first tool call until it hangs up.
    @MainActor
    private final class Client {
        let bridge: OhmOhmBrowserBridge
        let dispatcher: AgentToolDispatcher
        /// Made by the first script.
        private var repl: OhmJSREPL?
        private let artifacts: URL

        init(bridge: OhmOhmBrowserBridge, memory: MemoryVault?, artifacts: URL) {
            self.bridge = bridge
            self.artifacts = artifacts
            dispatcher = AgentToolDispatcher(
                bridge: bridge, memoryVault: memory, artifactsDirectory: artifacts,
                allowedToolNames: AgentToolCatalog.mcpToolNames)
        }

        /// Runs a script, whose tabs stay its own while it runs. The ones a command's script leaves open are the person's;
        /// a script that fails leaves none.
        func run(_ code: String, _ policy: AgentPolicyContext, isOneCommand: Bool) async throws -> String {
            bridge.isRunningScript = true
            defer { bridge.isRunningScript = false }
            let repl = repl ?? OhmJSREPL(dispatcher: dispatcher, artifactsDirectory: artifacts)
            self.repl = repl
            let result = try await repl.evaluate(code, context: policy)
            if isOneCommand { bridge.keepOwnTabs() }
            return (result.logs + [result.valueJSON]).joined(separator: "\n")
        }

        /// Lets go of every page as the connection ends. The tabs it opened are the person's to keep, as it was told
        /// they would be; one a script still running only borrowed closes.
        func end() {
            bridge.release()
            bridge.keepOwnTabs(except: repl?.borrowedTabs ?? [])
            bridge.closeOwnTabs()
        }
    }

    /// Names one question, so an agent that stops waiting closes its own.
    private final class Question: Sendable {}

    // MARK: - Static Variables

    /// Where Settings keeps whether the command line may reach Ohm.
    static let enabledKey = "ohm.cli.isEnabled"

    /// The socket this launch should listen on now, or nil for none. On normal
    /// launches, the user-owned local socket (`0700` dir, `0600` key, Private
    /// Space excluded) is enabled by default unless turned off in Settings so
    /// `ohm` works with zero copy-paste friction. Isolated test launches never
    /// touch the user's socket unless explicitly pointed at a separate path.
    private static var wantedSocket: URL? {
        let environment = ProcessInfo.processInfo.environment
        let isForced = environment["OHM_ENABLE_EXTERNAL_CLI"] == "1"
        let standard = OhmUnixMCPServer.defaultSocketURL.standardizedFileURL
        guard BrowserLaunchEnvironment.current.requiresIsolation else {
            let enabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
            return isForced || enabled ? standard : nil
        }
        guard isForced, let path = environment["OHM_MCP_SOCKET"], path.hasPrefix("/") else { return nil }
        let socket = URL(filePath: path).standardizedFileURL
        let isStandard =
            socket.deletingLastPathComponent().resolvingSymlinksInPath()
            == standard.deletingLastPathComponent().resolvingSymlinksInPath()
        return isStandard ? nil : socket
    }

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let approvals = BrowserAgentApprovals()
    private var server: OhmUnixMCPServer?
    private var controlServer: LocalUnixJSONControlServer?
    private var clients: [UUID: Client] = [:]
    /// The tabs taken out of each chat `ohmd` runs, by the page the device it is for named. A tab stays out as long as
    /// that page does, wherever it goes meanwhile.
    private var takenOut: [UUID: [String: Set<UUID>]] = [:]
    /// The socket opened, or being opened.
    private var socket: URL?
    /// The socket path and inode this host actually bound and owns.
    private var startedSocket: (path: String, dev: dev_t, ino: ino_t)?
    /// The per-session artifacts directory this host created and owns.
    private var ownedArtifacts: (url: URL, dev: dev_t, ino: ino_t)?
    /// The opening or closing in progress, which the next one waits for.
    private var transition: Task<Void, Never>?
    private var preferences: (any NSObjectProtocol)?
    private lazy var memory = OhmLocalMemoryBackend()

    // MARK: - Initializers

    init(application: BrowserMacApplication) {
        self.application = application
    }

    // MARK: - Actions - Lifecycle

    /// Follows the person's choice in Settings from now on.
    func start() {
        guard preferences == nil else { return }
        preferences = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow(Self.wantedSocket) }
        }
        follow(Self.wantedSocket)
    }

    /// Removes the socket and ends every connection, as the app quits.
    func stop() {
        if let preferences { NotificationCenter.default.removeObserver(preferences) }
        preferences = nil
        // The app may be gone before the server closes.
        unlinkStartedSocket()
        removeOwnedArtifacts()
        follow(nil)
    }

    private func follow(_ wanted: URL?) {
        guard wanted != socket else { return }
        socket = wanted
        let earlier = transition
        // Closing ends each connection's tabs, so the app lasts until that is done.
        let application = application
        transition = Task {
            await earlier?.value
            await close()
            if let wanted { await open(wanted) }
            withExtendedLifetime(application) {}
        }
    }

    private static let artifactsMarkerName = ".ohm-artifacts"

    private func open(_ socket: URL) async {
        let folder = socket.deletingLastPathComponent()
        let isDefaultFolder = socket.standardizedFileURL == OhmUnixMCPServer.defaultSocketURL.standardizedFileURL
        let artifacts = folder.appending(
            path: "artifacts-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        do {
            // Earlier versions left Ohm's own folder readable by other accounts.
            if isDefaultFolder {
                chmod(folder.path, 0o700)
                if let bundled = Bundle.main.url(
                    forResource: "ohm", withExtension: nil, subdirectory: "Helpers"
                )?.path ?? Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path as String?,
                    FileManager.default.isExecutableFile(atPath: bundled)
                {
                    let setup = ExternalAgentSetup()
                    if setup.cliSymlinkStatus(expectedTarget: bundled) == .missing {
                        _ = try? setup.installCLISymlink(from: bundled)
                    }
                }
            }
            let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: folder.appending(path: "mcp.key"))
            guard mkdir(artifacts.path, 0o700) == 0 else {
                let err = errno
                throw OhmUnixMCPError.directoryPermissionFailed(artifacts.path + " (\(String(cString: strerror(err))))")
            }
            var dirStat = stat()
            guard lstat(artifacts.path, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR,
                dirStat.st_uid == geteuid()
            else {
                throw OhmUnixMCPError.directoryPermissionFailed(artifacts.path)
            }
            ownedArtifacts = (url: artifacts, dev: dirStat.st_dev, ino: dirStat.st_ino)
            let markerPath = artifacts.appending(path: Self.artifactsMarkerName).path
            let markerFD = Darwin.open(markerPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard markerFD >= 0 else {
                let err = errno
                removeOwnedArtifacts()
                throw OhmUnixMCPError.directoryPermissionFailed(markerPath + " (\(String(cString: strerror(err))))")
            }
            Darwin.close(markerFD)
            let server = OhmUnixMCPServer(
                socketURL: socket, sessionNonce: key,
                dispatcherFactory: { [weak self] identity in
                    await self?.dispatcher(for: identity, artifacts: artifacts) ?? AgentToolDispatcher()
                },
                clientAuthorizationHandler: { OhmUnixMCPServer.admission(of: $0) },
                onClientConnectionsChanged: { [weak self] _ in
                    Task { @MainActor in self?.releaseDisconnectedClients() }
                },
                onChatPages: { [weak self] chatID, pages in await self?.takeOut(pages, of: chatID) },
                policyContextProvider: { [weak self] in
                    await self?.policy() ?? AgentPolicyContext(isPrivateSpace: true, trustDialMode: .look)
                })
            do {
                try await server.start()
            } catch {
                removeOwnedArtifacts()
                throw error
            }
            var sockStat = stat()
            if lstat(socket.path, &sockStat) == 0 && (sockStat.st_mode & S_IFMT) == S_IFSOCK {
                startedSocket = (path: socket.path, dev: sockStat.st_dev, ino: sockStat.st_ino)
            }
            sweepStaleArtifacts(
                in: folder, keeping: artifacts.lastPathComponent, removeLegacyArtifacts: isDefaultFolder)
            self.server = server
            if isDefaultFolder {
                let control = LocalUnixJSONControlServer(
                    socketURL: OhmServiceManager().appControlSocketURL,
                    requiredNonce: key
                ) { [weak self] action, rawJSON in
                    guard let self else { return OhmJSON.string(["ok": false, "error": "Ohm is shutting down."]) }
                    return await self.handleDeviceControl(action: action, rawJSON: rawJSON)
                }
                try? control.start()
                self.controlServer = control
            }
            application.ohm.commandLineFailure = nil
        } catch {
            application.ohm.commandLineFailure = error.localizedDescription
        }
    }

    private func close() async {
        application.ohm.commandLineFailure = nil
        controlServer?.stop()
        controlServer = nil
        if let server {
            self.server = nil
            await server.stop()
        }
        unlinkStartedSocket()
        removeOwnedArtifacts()
        for client in clients.values { client.end() }
        clients.removeAll()
    }

    private func unlinkStartedSocket() {
        guard let started = startedSocket else { return }
        var sockStat = stat()
        if lstat(started.path, &sockStat) == 0,
            (sockStat.st_mode & S_IFMT) == S_IFSOCK,
            sockStat.st_dev == started.dev,
            sockStat.st_ino == started.ino
        {
            unlink(started.path)
        }
        startedSocket = nil
    }

    private func removeOwnedArtifacts() {
        guard let owned = ownedArtifacts else { return }
        var dirStat = stat()
        if lstat(owned.url.path, &dirStat) == 0,
            (dirStat.st_mode & S_IFMT) == S_IFDIR,
            dirStat.st_dev == owned.dev,
            dirStat.st_ino == owned.ino
        {
            try? FileManager.default.removeItem(at: owned.url)
        }
        ownedArtifacts = nil
    }

    private func sweepStaleArtifacts(in folder: URL, keeping currentName: String, removeLegacyArtifacts: Bool) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        let uid = geteuid()
        for name in names where name != currentName {
            let entryURL = folder.appending(path: name, directoryHint: .isDirectory)
            var entryStat = stat()
            guard lstat(entryURL.path, &entryStat) == 0,
                (entryStat.st_mode & S_IFMT) == S_IFDIR,
                entryStat.st_uid == uid
            else { continue }
            if name == "artifacts" {
                guard removeLegacyArtifacts else { continue }
                try? fm.removeItem(at: entryURL)
            } else if name.hasPrefix("artifacts-") {
                let suffix = String(name.dropFirst("artifacts-".count))
                guard UUID(uuidString: suffix) != nil else { continue }
                let markerURL = entryURL.appending(path: Self.artifactsMarkerName)
                var markerStat = stat()
                guard lstat(markerURL.path, &markerStat) == 0,
                    (markerStat.st_mode & S_IFMT) == S_IFREG,
                    markerStat.st_uid == uid
                else { continue }
                try? fm.removeItem(at: entryURL)
            }
        }
    }

    // MARK: - Actions - Stopping

    /// Whether the command line reaches Ohm now, so there is something to stop. One `ohm` command connects only for a
    /// moment, so who is connected right now doesn't say.
    var isListening: Bool { server != nil }

    /// Whether the person stopped every agent, which lasts until they let them continue or this opens again.
    var isStopped: Bool { server?.isStopped ?? false }

    /// Ends what every agent runs and closes its questions. Each later call is refused, whatever was allowed before.
    func stopAgents() {
        guard let server, !server.isStopped else { return }
        server.stopAllClients()
        approvals.dismissAll()
        for client in clients.values {
            client.end()
            Task {
                await client.dispatcher.stopComputerUse()
                await client.dispatcher.endComputerUse()
            }
        }
        clients.removeAll()
        let window = application.stackedWindowIDs.lazy.compactMap(application.windowCoordinator.existingModel).first
        window?.chrome.showNotice(
            BrowserNotice(
                message: String(localized: "Command Line Agents Stopped"), systemImage: "stop.circle",
                action: BrowserNoticeAction(title: String(localized: "Let Them Continue")) { [weak self] in
                    self?.letAgentsContinue()
                }))
    }

    func letAgentsContinue() { server?.resumeClients() }

    // MARK: - Actions - Clients

    private func dispatcher(for identity: MCPClientIdentity, artifacts: URL) async -> AgentToolDispatcher {
        let connectionID = identity.connectionID
        let bridge = OhmOhmBrowserBridge(
            application: application, agentName: String(localized: "Command Line"), agentClient: "ohm-cli",
            opensForPerson: identity.isOneCommand)
        bridge.homeSpaceID = identity.spaceID
        if let chatID = identity.chatID {
            // A chat Ohm hasn't heard about, such as after it opened again, reads no tab until it has.
            bridge.takenOut = { [weak self, unowned application] in
                self?.takenOut[chatID].map { $0.values.reduce(into: []) { $0.formUnion($1) } }
                    ?? Set(OhmMacDeviceLinkHost.openPages(in: application.browser.core).map(\.id))
            }
        }
        // The person's memory isn't isolated, so a test launch never opens it, only that of a home of its own.
        let isIsolated =
            BrowserLaunchEnvironment.current.requiresIsolation
            && ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil
        let client = Client(bridge: bridge, memory: isIsolated ? nil : memory.vault, artifacts: artifacts)
        // Stopped while this was being made, so it does nothing.
        guard !isStopped else {
            client.end()
            return client.dispatcher
        }
        bridge.stopAgents = { [weak self] in self?.stopAgents() }
        clients[connectionID] = client
        await client.dispatcher.setOnComputerStopped { [weak self] in
            await MainActor.run { _ = self?.server?.disconnectClient(id: connectionID) }
        }
        await client.dispatcher.setREPLEvaluator { [weak client] code, policy in
            guard let client else { throw AgentDispatchError.replUnavailable }
            return try await client.run(code, policy, isOneCommand: identity.isOneCommand)
        }
        return client.dispatcher
    }

    /// Takes the pages with these fingerprints out of chat `chatID`, and puts back every other.
    private func takeOut(_ pages: [String], of chatID: UUID) {
        let earlier = takenOut[chatID] ?? [:]
        let open = pages.isEmpty ? [] : OhmMacDeviceLinkHost.openPages(in: application.browser.core)
        takenOut[chatID] = Set(pages).reduce(into: [:]) { result, page in
            result[page] = (earlier[page] ?? []).union(
                open.filter { BrowserAskPageContext.fingerprint(of: $0.address) == page }.map(\.id))
        }
    }

    private func releaseDisconnectedClients() {
        let connected = Set(server?.connectedClients.map(\.id) ?? [])
        for (id, client) in clients where !connected.contains(id) {
            client.end()
            Task { await client.dispatcher.endComputerUse() }
            clients[id] = nil
        }
    }

    // MARK: - Actions - Policy

    /// What every connection may do, read again at each call so a change in
    /// Settings reaches the next one.
    private func policy() -> AgentPolicyContext {
        guard !isStopped else { return AgentPolicyContext(isPrivateSpace: true, trustDialMode: .look) }
        return AgentPolicyContext(
            trustDialMode: OhmAskTrust.saved.dial == .look ? .look : .ask,
            computerUseEnabled: OhmMacComputer.isEnabledForCommandLine,
            approvalHandler: { [weak self] request in await self?.approves(request) ?? false },
            workspaceApprovalHandler: { [weak self] request in
                WorkspaceApprovalDecision(allowed: await self?.approves(request) ?? false)
            },
            permissions: { [weak self] in
                guard await self?.isStopped == false else { return AgentPermissions(mode: .look) }
                return await OhmAskTrust.saved.permissions
            })
    }

    /// Who asks. The server doesn't say which connection it is, so one is named only when it must be the one.
    private var askingAgent: String {
        let names = Set(server?.connectedClients.map(\.identity.displayName) ?? [])
        return (names.count == 1 ? names.first : nil) ?? String(localized: "A command line agent")
    }

    /// Whether a new chat may work in the folder `request` names, where agents haven't worked before.
    private func approves(_ request: WorkspaceApprovalRequest) async -> Bool {
        // A yes names no folder, so without one there is nothing to ask.
        guard request.kind == .confirmCandidate else { return false }
        if OhmAskTrust.saved.permissions.usesFoundFolders { return true }
        let question = Question()
        return await withTaskCancellationHandler {
            await approvals.allows(
                BrowserAgentAction(
                    agentName: askingAgent, summary: request.actionSummary, site: "", isUndoable: false),
                for: ObjectIdentifier(question))
        } onCancel: {
            Task { @MainActor [approvals] in approvals.withdraw(ObjectIdentifier(question)) }
        }
    }

    private func approves(_ request: AgentApprovalRequest) async -> Bool {
        guard !Task.isCancelled else { return false }
        switch OhmAskTrust.saved.decision(on: request) {
        case .allow: return true
        case .block: return false
        case .ask: break
        }
        let action = BrowserAgentAction(
            agentName: askingAgent,
            summary: request.computer?.agentPrompt
                ?? [request.actionSummary, request.reason].compactMap(\.self).joined(separator: "\n\n"),
            text: request.steersLaterChats ? request.detail : nil, site: request.domain,
            isUndoable: request.proposedAction.tier < .tier2Irreversible)
        let question = Question()
        let isAllowed = await withTaskCancellationHandler {
            await approvals.allows(action, for: ObjectIdentifier(question)) { [weak self] in
                guard let self, action.isUndoable, !action.site.isEmpty else { return }
                if let ask = self.application.intelligence?.ask {
                    ask.trust.trust(action.site)
                } else {
                    var trust = OhmAskTrust.saved
                    trust.trust(action.site)
                    trust.save()
                }
            }
        } onCancel: {
            Task { @MainActor [approvals] in approvals.withdraw(ObjectIdentifier(question)) }
        }
        if isAllowed, let question = request.computer { ComputerAppGrants.saved.allowInChat(question) }
        return isAllowed
    }

    // MARK: - Actions - Local Device Link & Sync Control

    /// Handles local `0600` control socket commands from the `ohm` CLI so agents can
    /// enable hosting/sync, generate Tailscale+LAN invites, pair, and trigger sync
    /// without UI clicks.
    private func handleDeviceControl(action: String, rawJSON: String) async -> String {
        guard !isStopped else {
            return OhmJSON.string(["ok": false, "error": OhmMCPProtocol.stoppedByUserMessage])
        }
        let params = OhmJSON.parseObject(rawJSON) ?? [:]
        return OhmJSON.string(await dispatchDeviceControl(action: action, params: params))
    }

    /// Asks before the command line changes Device Link, never about what is so already. What lets another device do
    /// more here is Ohm's own safety, so it asks in every mode.
    private func confirmDeviceControl(summary: String, isUndoable: Bool = true, opensMac: Bool = false) async -> Bool {
        if !opensMac, OhmAskTrust.saved.dial == .handsFree {
            return true
        }
        let action = BrowserAgentAction(
            agentName: String(localized: "Command Line"),
            summary: summary,
            site: "Device Link",
            isUndoable: isUndoable
        )
        let question = Question()
        return await withTaskCancellationHandler {
            await approvals.allows(action, for: ObjectIdentifier(question)) {}
        } onCancel: {
            Task { @MainActor [approvals] in approvals.withdraw(ObjectIdentifier(question)) }
        }
    }

    private func dispatchDeviceControl(action: String, params: [String: Any]) async -> [String: Any] {
        let iso = ISO8601DateFormatter()

        // `status` never wakes Device Link if it has not been activated yet.
        if action == "status" {
            guard let deviceLink = application.intelligence?.deviceLink else {
                let defaults = UserDefaults.standard
                let hostingPref = defaults.bool(forKey: DeviceLinkSessionStore.hostingPreferenceKey)
                let peerSyncPref = defaults.bool(forKey: DeviceLinkSessionStore.peerSyncPreferenceKey)
                return [
                    "ok": true,
                    "source": "ohm-app",
                    "pid": Int(getpid()),
                    "host": Host.current().localizedName ?? "This Mac",
                    "isHosting": false,
                    "hostingConfigured": hostingPref,
                    "peerSyncEnabled": peerSyncPref,
                    "pairedCount": 0,
                    "paired": [],
                ]
            }
            await deviceLink.refreshTailscaleStatus()
            let identity = await deviceLink.bridge.identity()
            var reply: [String: Any] = [
                "ok": true,
                "source": "ohm-app",
                "pid": Int(getpid()),
                "host": identity.name,
                "deviceID": identity.deviceID.uuidString,
                "fingerprint": identity.shortFingerprint,
                "isHosting": deviceLink.isHosting,
                "peerSyncEnabled": deviceLink.isPeerSyncEnabled,
                "pairedCount": deviceLink.paired.count,
                "paired": deviceLink.paired.map { peer -> [String: Any] in
                    var row: [String: Any] = [
                        "id": peer.id.uuidString,
                        "name": peer.name,
                        "isMac": peer.isMac,
                        "access": peer.access.rawValue,
                        "syncGranted": peer.syncGranted,
                        "isReachable": peer.isReachable,
                        "pairedAt": iso.string(from: peer.pairedAt),
                        "lastSeenAt": iso.string(from: peer.lastSeenAt),
                    ]
                    if let route = deviceLink.bridge.activeRouteKind(for: peer.id) {
                        row["activeRoute"] = route.rawValue
                    }
                    return row
                },
            ]
            if let port = deviceLink.listeningPort { reply["listeningPort"] = Int(port) }
            if let dns = deviceLink.tailscaleDNSName { reply["tailscaleDNS"] = dns }
            if let ip = deviceLink.tailscaleIPv4 { reply["tailscaleIPv4"] = ip }
            if let last = deviceLink.lastPeerSyncSummary {
                var lastObj: [String: Any] = [
                    "peerID": last.peerID.uuidString,
                    "peerName": last.peerName,
                    "pulled": last.pulled,
                    "pushed": last.pushed,
                    "skippedLocked": last.skippedLocked,
                    "syncedAt": iso.string(from: last.syncedAt),
                ]
                if let routeKind = last.routeKind { lastObj["routeKind"] = routeKind }
                reply["lastSync"] = lastObj
            }
            if let error = deviceLink.lastPeerSyncError { reply["lastSyncError"] = error }
            return reply
        }

        let deviceLink = application.ohm.activate().deviceLink

        func resolvePeer(_ query: String) -> BrowserLinkedDevice? {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return deviceLink.paired.first {
                $0.id.uuidString.caseInsensitiveCompare(trimmed) == .orderedSame
                    || $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
            }
        }

        switch action {
        case "host":
            guard let enabled = params["enabled"] as? Bool else {
                return ["ok": false, "error": "Missing boolean 'enabled'."]
            }
            let summary =
                enabled
                ? String(localized: "Turn on Device Link hosting on this Mac")
                : String(localized: "Turn off Device Link hosting on this Mac")
            let peerSync = params["peerSync"] as? Bool ?? deviceLink.isPeerSyncEnabled
            if enabled != deviceLink.isHosting || peerSync != deviceLink.isPeerSyncEnabled {
                guard await confirmDeviceControl(summary: summary, opensMac: enabled) else {
                    return ["ok": false, "error": "Cancelled in Ohm."]
                }
                await deviceLink.setHosting(enabled)
                if peerSync != deviceLink.isPeerSyncEnabled { await deviceLink.setPeerSyncEnabled(peerSync) }
            }
            var reply: [String: Any] = [
                "ok": true,
                "isHosting": deviceLink.isHosting,
                "peerSyncEnabled": deviceLink.isPeerSyncEnabled,
            ]
            if let port = deviceLink.listeningPort { reply["listeningPort"] = Int(port) }
            if let dns = deviceLink.tailscaleDNSName { reply["tailscaleDNS"] = dns }
            if let ip = deviceLink.tailscaleIPv4 { reply["tailscaleIPv4"] = ip }
            return reply

        case "sync-enable":
            guard let enabled = params["enabled"] as? Bool else {
                return ["ok": false, "error": "Missing boolean 'enabled'."]
            }
            let summary =
                enabled
                ? String(localized: "Turn on Direct Sync over Device Link")
                : String(localized: "Turn off Direct Sync over Device Link")
            if enabled != deviceLink.isPeerSyncEnabled {
                guard await confirmDeviceControl(summary: summary) else {
                    return ["ok": false, "error": "Cancelled in Ohm."]
                }
                await deviceLink.setPeerSyncEnabled(enabled)
            }
            return [
                "ok": true,
                "peerSyncEnabled": deviceLink.isPeerSyncEnabled,
                "isHosting": deviceLink.isHosting,
            ]

        case "sync-grant":
            guard let target = params["device"] as? String, let peer = resolvePeer(target) else {
                return ["ok": false, "error": "No paired device matching '\((params["device"] as? String) ?? "")'."]
            }
            guard let enabled = params["enabled"] as? Bool else {
                return ["ok": false, "error": "Missing boolean 'enabled'."]
            }
            let summary =
                enabled
                ? String(localized: "Allow “\(peer.name)” to sync unlocked Spaces and tabs")
                : String(localized: "Stop syncing unlocked Spaces and tabs with “\(peer.name)”")
            if enabled != peer.syncGranted {
                guard await confirmDeviceControl(summary: summary, opensMac: enabled) else {
                    return ["ok": false, "error": "Cancelled in Ohm."]
                }
                await deviceLink.setSyncGranted(enabled, for: peer.id)
            }
            return ["ok": true, "device": peer.name, "syncGranted": enabled]

        case "pair":
            if let inviteURL = params["url"] as? String,
                !inviteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                let enableSync = params["enableSync"] as? Bool ?? false
                let hostLabel =
                    URL(string: inviteURL.trimmingCharacters(in: .whitespacesAndNewlines))
                    .flatMap { OhmDeviceLinkBridge.inviteHostName(from: $0) } ?? String(localized: "this Mac")
                let summary =
                    enableSync
                    ? String(localized: "Pair with “\(hostLabel)” and enable Direct Sync")
                    : String(localized: "Pair with “\(hostLabel)” over Device Link")
                guard await confirmDeviceControl(summary: summary, isUndoable: false, opensMac: true) else {
                    return ["ok": false, "error": "Cancelled in Ohm."]
                }
                if enableSync && !deviceLink.isPeerSyncEnabled {
                    await deviceLink.setPeerSyncEnabled(true)
                }
                let device: BrowserLinkedDevice
                do {
                    device = try await deviceLink.link(using: inviteURL, grantSync: enableSync)
                } catch {
                    return ["ok": false, "error": error.localizedDescription]
                }
                var deviceObj: [String: Any] = [
                    "id": device.id.uuidString,
                    "name": device.name,
                    "isMac": device.isMac,
                    "access": device.access.rawValue,
                    "syncGranted": device.syncGranted,
                    "isReachable": device.isReachable,
                ]
                if let route = deviceLink.bridge.activeRouteKind(for: device.id) {
                    deviceObj["activeRoute"] = route.rawValue
                }
                return [
                    "ok": true,
                    "device": deviceObj,
                    "peerSyncEnabled": deviceLink.isPeerSyncEnabled,
                ]
            }
            let grantsPeerSync = params["enableSync"] as? Bool == true
            let access: BrowserDeviceLinkAccess =
                (params["access"] as? String) == BrowserDeviceLinkAccess.tabsOnly.rawValue
                ? .tabsOnly : .askAndTabs
            let summary =
                grantsPeerSync
                ? String(localized: "Create a pairing invite that grants Direct Sync")
                : String(localized: "Create a Device Link pairing invite")
            guard await confirmDeviceControl(summary: summary, opensMac: true) else {
                return ["ok": false, "error": "Cancelled in Ohm."]
            }
            if !deviceLink.isHosting {
                if params["autoHost"] as? Bool == true {
                    await deviceLink.setHosting(true)
                } else {
                    return [
                        "ok": false,
                        "error": "Hosting is off. Run `ohm sync host --on` (or `ohm devices host --on`) first.",
                    ]
                }
            }
            if grantsPeerSync && !deviceLink.isPeerSyncEnabled {
                await deviceLink.setPeerSyncEnabled(true)
            }
            guard let invite = await deviceLink.makeInvite(grantsPeerSync: grantsPeerSync, access: access) else {
                return ["ok": false, "error": "Could not create a pairing invite."]
            }
            await deviceLink.refreshTailscaleStatus()
            var reply: [String: Any] = [
                "ok": true,
                "url": invite.url.absoluteString,
                "expiresAt": iso.string(from: invite.expiresAt),
                "peerSyncEnabled": deviceLink.isPeerSyncEnabled,
                "grantsPeerSync": grantsPeerSync,
                "access": access.rawValue,
            ]
            if let port = deviceLink.listeningPort { reply["listeningPort"] = Int(port) }
            if let dns = deviceLink.tailscaleDNSName { reply["tailscaleDNS"] = dns }
            if let ip = deviceLink.tailscaleIPv4 { reply["tailscaleIPv4"] = ip }
            return reply

        case "sync-now":
            if !deviceLink.isPeerSyncEnabled {
                return [
                    "ok": false,
                    "error": "Direct Sync is off. Run `ohm sync enable` first.",
                ]
            }
            var targetID: UUID?
            if let target = params["device"] as? String, !target.isEmpty {
                guard let peer = resolvePeer(target) else {
                    return ["ok": false, "error": "No paired device matching '\(target)'."]
                }
                guard peer.syncGranted else {
                    return [
                        "ok": false,
                        "error":
                            "Direct Sync is not granted for '\(peer.name)'. Run `ohm sync allow \"\(peer.name)\"` first.",
                    ]
                }
                targetID = peer.id
            }
            switch await deviceLink.runPeerSync(peerID: targetID) {
            case .busy:
                return ["ok": true, "busy": true, "summaries": []]
            case .completed(let summaries):
                if summaries.isEmpty, let error = deviceLink.lastPeerSyncError {
                    return ["ok": false, "error": error]
                }
                return [
                    "ok": true,
                    "busy": false,
                    "summaries": summaries.map { s -> [String: Any] in
                        var obj: [String: Any] = [
                            "peerID": s.peerID.uuidString,
                            "peerName": s.peerName,
                            "pulled": s.pulled,
                            "pushed": s.pushed,
                            "skippedLocked": s.skippedLocked,
                            "syncedAt": iso.string(from: s.syncedAt),
                        ]
                        if let routeKind = s.routeKind { obj["routeKind"] = routeKind }
                        return obj
                    },
                ]
            }

        case "access":
            guard let target = params["device"] as? String, let peer = resolvePeer(target) else {
                return ["ok": false, "error": "No paired device matching '\((params["device"] as? String) ?? "")'."]
            }
            guard let rawAccess = params["access"] as? String else {
                return ["ok": false, "error": "Missing access ('tabs' or 'ask')."]
            }
            let access: BrowserDeviceLinkAccess
            switch rawAccess.lowercased() {
            case "tabs", "tabsonly", "tabs-only": access = .tabsOnly
            case "ask", "askandtabs", "ask+tabs": access = .askAndTabs
            default: return ["ok": false, "error": "Unknown access '\(rawAccess)'. Use 'tabs' or 'ask'."]
            }
            if access != peer.access {
                let summary =
                    access == .askAndTabs
                    ? String(localized: "Let “\(peer.name)” run Ask on this Mac and answer for you")
                    : String(localized: "Let “\(peer.name)” only see tabs and read Ask")
                guard await confirmDeviceControl(summary: summary, opensMac: access == .askAndTabs) else {
                    return ["ok": false, "error": "Cancelled in Ohm."]
                }
                await deviceLink.setAccess(access, for: peer.id)
            }
            return ["ok": true, "device": peer.name, "access": access.rawValue]

        case "revoke":
            guard let target = params["device"] as? String, let peer = resolvePeer(target) else {
                return ["ok": false, "error": "No paired device matching '\((params["device"] as? String) ?? "")'."]
            }
            guard await confirmDeviceControl(summary: String(localized: "Remove linked device “\(peer.name)”")) else {
                return ["ok": false, "error": "Cancelled in Ohm."]
            }
            await deviceLink.revoke(peer.id)
            return ["ok": true, "revoked": peer.id.uuidString, "name": peer.name]

        case "tabs":
            guard let target = params["device"] as? String, let peer = resolvePeer(target) else {
                return ["ok": false, "error": "No paired device matching '\((params["device"] as? String) ?? "")'."]
            }
            do {
                let tabs = try await deviceLink.tabs(on: peer.id)
                return [
                    "ok": true,
                    "tabs": tabs.map {
                        [
                            "id": $0.id.uuidString,
                            "title": $0.title,
                            "urlString": $0.address,
                            "spaceName": $0.spaceName,
                            "isActive": $0.isActive,
                        ]
                    },
                ]
            } catch {
                return ["ok": false, "error": error.localizedDescription]
            }

        case "open":
            guard let target = params["device"] as? String, let peer = resolvePeer(target) else {
                return ["ok": false, "error": "No paired device matching '\((params["device"] as? String) ?? "")'."]
            }
            guard let urlString = params["url"] as? String else {
                return ["ok": false, "error": "Missing url."]
            }
            guard await confirmDeviceControl(summary: String(localized: "Send a tab to “\(peer.name)”")) else {
                return ["ok": false, "error": "Cancelled in Ohm."]
            }
            do {
                try await deviceLink.bridge.sendTab(address: urlString, title: nil, to: peer.id)
                return ["ok": true]
            } catch {
                return ["ok": false, "error": error.localizedDescription]
            }

        default:
            return ["ok": false, "error": "Unknown device control action '\(action)'."]
        }
    }
}
