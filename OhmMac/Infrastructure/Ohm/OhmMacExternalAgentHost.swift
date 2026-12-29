import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import OhmMemory

/// Lets the `ohm` CLI reach the running Ohm over a user-only Unix socket with a persistent key.
/// Each connection gets an isolated bridge, dispatcher, and script environment.
@MainActor
final class OhmMacExternalAgentHost {
    // MARK: - Types

    /// One connection, from its first tool call until it hangs up.
    @MainActor
    private final class Client {
        let bridge: OhmOhmBrowserBridge
        let dispatcher: AgentToolDispatcher
        private var repl: OhmJSREPL?
        private let artifacts: URL

        init(bridge: OhmOhmBrowserBridge, memory: MemoryVault?, artifacts: URL) {
            self.bridge = bridge
            self.artifacts = artifacts
            dispatcher = AgentToolDispatcher(
                bridge: bridge, memoryVault: memory, artifactsDirectory: artifacts,
                allowedToolNames: AgentToolCatalog.mcpToolNames)
        }

        func run(
            _ code: String, _ policy: AgentPolicyContext, isOneCommand: Bool, timeoutSeconds: TimeInterval? = nil
        ) async throws -> String {
            bridge.isRunningScript = true
            defer {
                bridge.isRunningScript = false
                if isOneCommand {
                    bridge.releaseRenderingHolds()
                } else {
                    bridge.refreshHoldIdleTimers()
                }
            }
            let repl = repl ?? OhmJSREPL(dispatcher: dispatcher, artifactsDirectory: artifacts)
            self.repl = repl
            defer { bridge.keepWarm(repl.keptTabs) }
            let result = try await repl.evaluate(code, context: policy, timeoutSeconds: timeoutSeconds)
            guard isOneCommand else { return result.reply }
            return (result.logs + [result.valueJSON]).joined(separator: "\n")
        }

        func end() {
            bridge.release()
            if bridge.keepsBackgroundAgentTabs { return bridge.reapIdleAgentTabs() }
            bridge.closeOwnTabs()
        }
    }

    private final class Question: Sendable {}

    // MARK: - Static Variables

    private static let sharedCLIAgentID = UUID(uuidString: "00000000-0000-4000-8000-00000000c111")!
    private static let artifactsMarkerName = ".ohm-artifacts"
    private nonisolated(unsafe) static let isoFormatter = ISO8601DateFormatter()
    static let enabledKey = "ohm.cli.isEnabled"

    /// Socket to listen on now. Normal launches default to enabled; isolated launches require an explicit custom path.
    private static var wantedSocket: URL? {
        let env = ProcessInfo.processInfo.environment
        let isForced = env["OHM_ENABLE_EXTERNAL_CLI"] == "1"
        let standard = OhmUnixMCPServer.defaultSocketURL.standardizedFileURL
        guard BrowserLaunchEnvironment.current.requiresIsolation else {
            return isForced || (UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true) ? standard : nil
        }
        guard isForced, let path = env["OHM_MCP_SOCKET"], path.hasPrefix("/") else { return nil }
        let socket = URL(filePath: path).standardizedFileURL
        let isStandard =
            socket.deletingLastPathComponent().resolvingSymlinksInPath()
            == standard.deletingLastPathComponent().resolvingSymlinksInPath()
        return isStandard ? nil : socket
    }

    // MARK: - Variables

    unowned let application: BrowserMacApplication
    private let approvals = BrowserAgentApprovals()
    private var server: OhmUnixMCPServer?
    private var controlServer: LocalUnixJSONControlServer?
    private var clients: [UUID: Client] = [:]
    /// What one-shot commands were shown, which outlives each one's connection.
    private let commandOutlines = OhmOhmBrowserBridge.Outlines()
    private var takenOut: [UUID: [String: Set<UUID>]] = [:]
    private var socket: URL?
    private var startedSocket: (path: String, dev: dev_t, ino: ino_t)?
    private var ownedArtifacts: (url: URL, dev: dev_t, ino: ino_t)?
    private var transition: Task<Void, Never>?
    private var lastObservedEnabled: Bool?
    private var preferences: (any NSObjectProtocol)?
    private lazy var memory = OhmLocalMemoryBackend()

    // MARK: - Initializers

    init(application: BrowserMacApplication) { self.application = application }

    // MARK: - Actions - Lifecycle

    func start() {
        guard preferences == nil else { return }
        lastObservedEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool
        preferences = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let enabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool
                guard enabled != self.lastObservedEnabled else { return }
                self.lastObservedEnabled = enabled
                self.follow(Self.wantedSocket)
            }
        }
        follow(Self.wantedSocket)
    }

    func stop() {
        if let preferences { NotificationCenter.default.removeObserver(preferences) }
        preferences = nil
        unlinkStartedSocket()
        removeOwnedArtifacts()
        follow(nil)
    }

    private func follow(_ wanted: URL?) {
        guard wanted != socket else { return }
        socket = wanted
        let earlier = transition
        let application = application
        transition = Task {
            await earlier?.value
            await close()
            if let wanted { await open(wanted) }
            withExtendedLifetime(application) {}
        }
    }

    private func open(_ socket: URL) async {
        func permError(_ path: String, _ err: Int32? = nil) -> OhmUnixMCPError {
            .directoryPermissionFailed(err.map { "\(path) (\(String(cString: strerror($0))))" } ?? path)
        }
        let folder = socket.deletingLastPathComponent()
        let isDefaultFolder = socket.standardizedFileURL == OhmUnixMCPServer.defaultSocketURL.standardizedFileURL
        let artifacts = folder.appending(
            path: "artifacts-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        do {
            if isDefaultFolder {
                chmod(folder.path, 0o700)
                let bundled =
                    Bundle.main.url(forResource: "ohm", withExtension: nil, subdirectory: "Helpers")?.path
                    ?? Bundle.main.bundleURL.appending(path: "Contents/Helpers/ohm").path
                let setup = ExternalAgentSetup()
                if FileManager.default.isExecutableFile(atPath: bundled) {
                    Task.detached(priority: .utility) { OhmConnectedAgents.keepUp(binary: bundled) }
                    switch setup.cliSymlinkHealth(expectedTarget: bundled) {
                    case .missing, .linked(_, true), .linkedElsewhere(_, true):
                        _ = try? setup.installCLISymlink(from: bundled)
                    case .linked(_, false), .linkedElsewhere(_, false), .foreign, .occupied:
                        break
                    }
                }
            }
            let key = try OhmUnixMCPServer.loadOrCreatePersistentKey(at: folder.appending(path: "mcp.key"))
            guard mkdir(artifacts.path, 0o700) == 0 else { throw permError(artifacts.path, errno) }
            guard let dirStat = Self.statMatching(artifacts.path, type: S_IFDIR, uid: geteuid()) else {
                throw permError(artifacts.path)
            }
            ownedArtifacts = (url: artifacts, dev: dirStat.st_dev, ino: dirStat.st_ino)
            let markerPath = artifacts.appending(path: Self.artifactsMarkerName).path
            let markerFD = Darwin.open(markerPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard markerFD >= 0 else {
                let err = errno
                removeOwnedArtifacts()
                throw permError(markerPath, err)
            }
            Darwin.close(markerFD)
            let server = OhmUnixMCPServer(
                socketURL: socket, sessionNonce: key,
                dispatcherFactory: { [weak self] in
                    await self?.dispatcher(for: $0, artifacts: artifacts) ?? AgentToolDispatcher()
                },
                clientAuthorizationHandler: { OhmUnixMCPServer.admission(of: $0) },
                onClientConnectionsChanged: { [weak self] _ in
                    Task { @MainActor in self?.releaseDisconnectedClients() }
                },
                onChatPages: { [weak self] in await self?.takeOut($1, of: $0) },
                policyContextProvider: { [weak self] in
                    await self?.policy() ?? AgentPolicyContext(isPrivateSpace: true, trustDialMode: .look)
                })
            do { try await server.start() } catch {
                removeOwnedArtifacts()
                throw error
            }
            if let s = Self.statMatching(socket.path, type: S_IFSOCK) {
                startedSocket = (socket.path, s.st_dev, s.st_ino)
            }
            sweepStaleArtifacts(in: folder, keeping: artifacts.lastPathComponent, removeLegacy: isDefaultFolder)
            self.server = server
            let control = LocalUnixJSONControlServer(
                socketURL: folder.appending(path: OhmServiceManager().appControlSocketURL.lastPathComponent),
                requiredNonce: key, maxLineBytes: CapacityLimits.current.filterListBytes * 2
            ) { [weak self] action, rawJSON in
                guard let self else { return OhmJSON.string(["ok": false, "error": "Ohm is shutting down."]) }
                return await self.handleDeviceControl(action: action, rawJSON: rawJSON)
            }
            try? control.start()
            controlServer = control
            application.ohm.commandLineFailure = nil
        } catch { application.ohm.commandLineFailure = error.localizedDescription }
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

    private static func statMatching(
        _ path: String, type: mode_t, uid: uid_t? = nil, dev: dev_t? = nil, ino: ino_t? = nil
    ) -> stat? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == type,
            uid.map({ info.st_uid == $0 }) ?? true,
            dev.map({ info.st_dev == $0 }) ?? true,
            ino.map({ info.st_ino == $0 }) ?? true
        else { return nil }
        return info
    }

    private func unlinkStartedSocket() {
        if let s = startedSocket, Self.statMatching(s.path, type: S_IFSOCK, dev: s.dev, ino: s.ino) != nil {
            unlink(s.path)
        }
        startedSocket = nil
    }

    private func removeOwnedArtifacts() {
        if let o = ownedArtifacts, Self.statMatching(o.url.path, type: S_IFDIR, dev: o.dev, ino: o.ino) != nil {
            try? FileManager.default.removeItem(at: o.url)
        }
        ownedArtifacts = nil
    }

    private func sweepStaleArtifacts(in folder: URL, keeping currentName: String, removeLegacy: Bool) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        let uid = geteuid()
        for name in names where name != currentName {
            let entryURL = folder.appending(path: name, directoryHint: .isDirectory)
            guard Self.statMatching(entryURL.path, type: S_IFDIR, uid: uid) != nil else { continue }
            let marker = entryURL.appending(path: Self.artifactsMarkerName).path
            if (name == "artifacts" && removeLegacy)
                || (name.hasPrefix("artifacts-") && UUID(uuidString: String(name.dropFirst(10))) != nil
                    && Self.statMatching(marker, type: S_IFREG, uid: uid) != nil)
            {
                try? fm.removeItem(at: entryURL)
            }
        }
    }

    // MARK: - Actions - Stopping

    var isStopped: Bool { server?.isStopped ?? false }
    var isListening: Bool { server != nil }
    var connectedClients: [MCPConnectedClient] { server?.connectedClients ?? [] }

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
        application.stackedWindowIDs.lazy.compactMap(application.windowCoordinator.existingModel).first?.chrome
            .showNotice(
                BrowserNotice(
                    message: String(localized: "Command Line Agents Stopped"), systemImage: "stop.circle",
                    action: BrowserNoticeAction(title: String(localized: "Let Them Continue")) { [weak self] in
                        self?.letAgentsContinue()
                    }))
    }

    func letAgentsContinue() {
        server?.resumeClients()
    }

    // MARK: - Actions - Clients

    private func dispatcher(for identity: MCPClientIdentity, artifacts: URL) async -> AgentToolDispatcher {
        let connectionID = identity.connectionID
        let ownAgentID = identity.isOneCommand ? Self.sharedCLIAgentID : UUID()
        let bridge = OhmOhmBrowserBridge(
            application: application, agentName: String(localized: "Command Line"), agentClient: "ohm-cli",
            agentID: ownAgentID,
            keepsBackgroundAgentTabs: identity.isOneCommand,
            sharing: identity.isOneCommand ? commandOutlines : nil)
        bridge.homeSpaceID = identity.spaceID
        if let chatID = identity.chatID {
            bridge.takenOut = { [weak self, unowned application] in
                self?.takenOut[chatID].map { $0.values.reduce(into: []) { $0.formUnion($1) } }
                    ?? Set(OhmMacDeviceLinkHost.openPages(in: application.browser.core).map(\.id))
            }
        }
        let isIsolated =
            BrowserLaunchEnvironment.current.requiresIsolation
            && ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil
        let client = Client(bridge: bridge, memory: isIsolated ? nil : memory.vault, artifacts: artifacts)
        guard !isStopped else {
            client.end()
            return client.dispatcher
        }
        clients[connectionID] = client
        await client.dispatcher.setOnComputerStopped { [weak self] in
            await MainActor.run { _ = self?.server?.disconnectClient(id: connectionID) }
        }
        await client.dispatcher.setOtherAgentTabCheck { [weak self] tabID in
            await MainActor.run {
                guard let self else { return false }
                let inspector = OhmOhmBrowserBridge(application: self.application)
                for space in inspector.spaces() {
                    if let tab = space.tabs.models.first(where: { $0.id == tabID }),
                        !tab.placement.isPersons, tab.agentID != ownAgentID
                    {
                        return true
                    }
                }
                return false
            }
        }
        await client.dispatcher.setAllowsUnthreadedScheduleAccess(true) { [weak self] in
            await MainActor.run {
                guard let self else { return [] }
                return Set(OhmOhmBrowserBridge(application: self.application).spaces().map(\.id))
            }
        }
        await client.dispatcher.setScheduledTaskStoreProvider { [weak self] in
            await MainActor.run { self?.application.ohm.activate().ask.scheduledTaskStore }
        }
        await client.dispatcher.setREPLEvaluator { [weak client] code, policy, timeoutSeconds in
            guard let client else { throw AgentDispatchError.replUnavailable }
            return try await client.run(
                code, policy, isOneCommand: identity.isOneCommand, timeoutSeconds: timeoutSeconds)
        }
        return client.dispatcher
    }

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

    private func policy() -> AgentPolicyContext {
        guard !isStopped else { return AgentPolicyContext(isPrivateSpace: true, trustDialMode: .look) }
        return AgentPolicyContext(
            trustDialMode: OhmAskTrust.saved.dial,
            computerUseEnabled: OhmMacComputer.isEnabled,
            approvalHandler: { [weak self] request in await self?.approves(request) ?? false },
            workspaceApprovalHandler: { [weak self] request in
                WorkspaceApprovalDecision(allowed: await self?.approves(request) ?? false)
            },
            permissions: { [weak self] in
                guard await self?.isStopped == false else { return AgentPermissions(mode: .look) }
                return await OhmAskTrust.saved.permissions
            })
    }

    private var askingAgent: String {
        let names = Set(server?.connectedClients.map(\.identity.displayName) ?? [])
        return (names.count == 1 ? names.first : nil) ?? String(localized: "A command line agent")
    }

    private func askApproval(_ action: BrowserAgentAction, onAlwaysAllow: @MainActor () -> Void = {}) async -> Bool {
        let id = ObjectIdentifier(Question())
        return await withTaskCancellationHandler {
            await approvals.allows(action, for: id, onAlwaysAllow: onAlwaysAllow)
        } onCancel: {
            Task { @MainActor [approvals] in approvals.withdraw(id) }
        }
    }

    private func approves(_ request: WorkspaceApprovalRequest) async -> Bool {
        guard request.kind == .confirmCandidate else { return false }
        if OhmAskTrust.saved.permissions.hasFullAccess { return true }
        return await askApproval(
            BrowserAgentAction(agentName: askingAgent, summary: request.actionSummary, site: "", isUndoable: false))
    }

    private func approves(_ request: AgentApprovalRequest) async -> Bool {
        guard !Task.isCancelled else { return false }
        let signsIn = request.toolName == AgentToolDispatcher.signInTool
        if !signsIn, request.computer != nil {
            switch OhmAskTrust.saved.decision(on: request) {
            case .allow: return true
            case .block: return false
            case .ask: break
            }
        }
        let action = BrowserAgentAction(
            agentName: askingAgent,
            summary: request.computer?.agentPrompt
                ?? [request.actionSummary, signsIn ? nil : request.reason].compactMap(\.self)
                .joined(separator: "\n\n"),
            site: request.domain, isUndoable: !signsIn && request.proposedAction.tier < .tier2Irreversible,
            isThePersons: signsIn)
        let isAllowed = await askApproval(action)
        if isAllowed, signsIn, let tabID = request.tabID {
            _ = await OhmOhmBrowserBridge(application: application).focusTab(id: tabID)
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        }
        if isAllowed, let question = request.computer { ComputerAppGrants.saved.allowInChat(question) }
        return isAllowed
    }

    // MARK: - Actions - Sync and linked devices

    private func handleDeviceControl(action: String, rawJSON: String) async -> String {
        guard !isStopped else { return OhmJSON.string(["ok": false, "error": OhmMCPProtocol.stoppedByUserMessage]) }
        let params = OhmJSON.parseObject(rawJSON) ?? [:]
        if action == "adblock" { return OhmJSON.string(await controlAdBlocker(params)) }
        if action == "schedule" { return OhmJSON.string(await controlSchedule(params)) }
        if action == "thread" { return OhmJSON.string(await controlThread(params)) }
        return OhmJSON.string(await dispatchDeviceControl(action: action, params: params))
    }

    private static var hasPersistedSchedules: Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: OhmScheduledTaskStore.defaultStoreURL.path),
            let size = (attrs[.size] as? NSNumber)?.uint64Value
        else { return false }
        return size > 2
    }

    private static func resolveScheduleModel(
        params: [String: Any], existing: OhmScheduledTask?, ask: AskSessionStore
    ) throws -> OhmScheduledTask.ModelSelection {
        let providers = ask.providers(for: nil).map { provider in
            AgentOrchestratorProviderInfo(
                id: provider.id, label: provider.title, isReady: provider.isReady, status: provider.status,
                models: provider.models.map { model in
                    AgentOrchestratorModelInfo(
                        id: model.id, label: model.title, isDefault: model.isDefault,
                        defaultEffort: model.defaultEffortID,
                        efforts: model.efforts.map { .init(id: $0.id, label: $0.title) })
                })
        }
        return try OhmScheduledTask.resolveModel(
            provider: params["provider"] as? String,
            model: params["model"] as? String,
            effort: params["effort"] as? String,
            existing: existing,
            in: providers)
    }

    private func liveScheduledTaskStore(activateIfPersisted: Bool) -> OhmScheduledTaskStore? {
        if let existing = application.intelligence?.ask.scheduledTaskStore { return existing }
        guard activateIfPersisted, Self.hasPersistedSchedules else { return nil }
        return application.ohm.activate().ask.scheduledTaskStore
    }

    private func controlSchedule(_ params: [String: Any]) async -> [String: Any] {
        func fail(_ error: String) -> [String: Any] { ["ok": false, "error": error] }
        let verb = (params["verb"] as? String) ?? "list"
        let bridge = OhmOhmBrowserBridge(application: application)
        let visibleSpaces = bridge.spaces()
        let visibleSpaceIDs = Set(visibleSpaces.map(\.id))
        let isVisible: (OhmScheduledTask) -> Bool = { [weak self] task in
            if let spaceID = task.ownerSpaceID, !visibleSpaceIDs.contains(spaceID) { return false }
            if let boundThreadID = task.boundThreadID,
                let ask = self?.application.intelligence?.ask,
                let thread = ask.threadMetadata(boundThreadID)
            {
                return ask.isVisible(thread)
            }
            return true
        }
        switch verb {
        case "list":
            guard let store = liveScheduledTaskStore(activateIfPersisted: true) else {
                return ["ok": true, "tasks": [] as [Any]]
            }
            let visible = store.allTasks().filter(isVisible)
            let base = await store.webhookServer?.publicBaseURL()
            return ["ok": true, "tasks": visible.map { store.reply(for: $0, publicBase: base) }]
        case "create":
            guard let title = params["title"] as? String, !title.isEmpty,
                let prompt = params["prompt"] as? String, !prompt.isEmpty
            else { return fail("schedule create requires title and prompt.") }
            let scheduleType = (params["scheduleType"] as? String) ?? ""
            let schedule: OhmTaskSchedule
            switch scheduleType {
            case "interval":
                guard let secs = params["everySeconds"] as? Int else {
                    return fail("interval requires everySeconds.")
                }
                schedule = .interval(everySeconds: secs)
            case "fixed_time":
                guard let hour = params["hour"] as? Int, let minute = params["minute"] as? Int else {
                    return fail("fixed_time requires hour and minute.")
                }
                schedule = .fixedTime(hour: hour, minute: minute, weekdays: params["weekdays"] as? [Int])
            case "webhook": schedule = .webhook(.init())
            case "once":
                guard let raw = params["runAt"] as? String,
                    let date = Self.isoFormatter.date(from: raw)
                else { return fail("once requires ISO-8601 runAt.") }
                schedule = .once(runAt: date)
            default:
                return fail("scheduleType must be interval, fixed_time, once or webhook.")
            }
            let activeShownSpace = bridge.activeBrowser?.shownSpace
            if let activeShownSpace, !visibleSpaceIDs.contains(activeShownSpace.id) {
                return fail("Switch to an unlocked, non-private Space before creating a scheduled task.")
            }
            guard let spaceID = activeShownSpace?.id ?? bridge.workingSpace?.id ?? visibleSpaces.first?.id else {
                return fail("No unlocked, non-private Space is available for this scheduled task.")
            }
            let ask = application.ohm.activate().ask
            if ask.runsLocally, ask.providers.isEmpty { await ask.refreshProviders() }
            let modelChoice: OhmScheduledTask.ModelSelection
            do {
                modelChoice = try Self.resolveScheduleModel(params: params, existing: nil, ask: ask)
            } catch { return fail(error.localizedDescription) }
            let skipIfBusy = params["skipIfBusy"] as? Bool ?? false
            let notifyOnlyIfActionNeeded = params["notifyOnlyIfActionNeeded"] as? Bool ?? false
            let bound: BrowserAskThread?
            if let raw = params["threadID"] as? String {
                guard let id = UUID(uuidString: raw), let thread = ask.visibleThread(id),
                    thread.spaceID == spaceID, thread.hostDeviceID == nil, !thread.isDelegatedChild,
                    !ask.touchesPrivateSpace(thread)
                else { return fail("Choose a visible local thread in this Space.") }
                bound = thread
            } else {
                bound = nil
            }
            let freshSession = params["freshSession"] as? Bool ?? (bound == nil)
            guard bound != nil || freshSession else { return fail("Choose a thread or start a fresh session.") }
            let command = params["gateCommand"] as? String
            let workspace = params["workspacePath"] as? String ?? bound?.workspacePath
            if let command {
                let directory = workspace ?? FileManager.default.homeDirectoryForCurrentUser.path
                guard OhmAskTrust.saved.dial != .look else { return fail("Read only mode blocks shell gates.") }
                let approved =
                    OhmAskTrust.saved.permissions.hasFullAccess
                    ? false
                    : await approves(
                        AgentApprovalRequest(
                            toolName: "schedule_task", domain: "",
                            actionSummary: "Run scheduled shell command in \(directory)\n\(command)",
                            reversibility: .irreversible, detail: prompt, kind: .command))
                let current = OhmAskTrust.saved.permissions
                guard
                    ScheduledTaskGatePolicy().allows(
                        isPrivate: !bridge.spaces().contains { $0.id == spaceID },
                        readOnly: current.mode == .look, fullAccess: current.hasFullAccess, approved: approved)
                else { return fail("Gate command not approved.") }
            } else if !schedule.isOnce, OhmAskTrust.saved.dial == .ask {
                guard
                    await confirmDeviceControl(
                        summary: "Create recurring scheduled task “\(title)”",
                        site: String(localized: "Scheduled Tasks"), isUndoable: true)
                else { return fail("Cancelled in Ohm.") }
            }
            guard let live = ask.scheduledTaskStore, !Task.isCancelled, !isStopped else {
                return fail("Couldn’t activate the scheduled task store.")
            }
            do {
                let candidate = OhmScheduledTask(
                    title: title, prompt: prompt, schedule: schedule,
                    enabled: params["enabled"] as? Bool ?? true, boundThreadID: bound?.id, ownerSpaceID: spaceID,
                    freshSession: freshSession,
                    providerID: modelChoice.providerID, modelID: modelChoice.modelID, effortID: modelChoice.effortID,
                    gateCommand: command, gateTimeoutSeconds: params["gateTimeoutSeconds"] as? Int ?? 30,
                    skipIfBusy: skipIfBusy, notifyOnlyIfActionNeeded: notifyOnlyIfActionNeeded,
                    workspacePath: workspace)
                try ask.checkScheduledWake(candidate, checkBusy: false)
                let created = try live.create(candidate)
                let base = await live.webhookServer?.publicBaseURL()
                return ["ok": true, "task": live.reply(for: created, publicBase: base), "id": created.id.uuidString]
            } catch { return fail(error.localizedDescription) }
        case "update":
            guard let rawID = params["id"] as? String, let id = UUID(uuidString: rawID) else {
                return fail("Missing or invalid task UUID.")
            }
            guard let store = liveScheduledTaskStore(activateIfPersisted: true),
                let existing = store.allTasks().first(where: { $0.id == id }), isVisible(existing)
            else {
                return fail("Scheduled task not found.")
            }
            let ask = application.ohm.activate().ask
            if ask.runsLocally, ask.providers.isEmpty { await ask.refreshProviders() }
            let modelChoice: OhmScheduledTask.ModelSelection
            do {
                modelChoice = try Self.resolveScheduleModel(params: params, existing: existing, ask: ask)
            } catch { return fail(error.localizedDescription) }
            let schedule: OhmTaskSchedule
            if let scheduleType = params["scheduleType"] as? String {
                switch scheduleType {
                case "interval":
                    guard let secs = params["everySeconds"] as? Int else {
                        return fail("interval requires everySeconds.")
                    }
                    schedule = .interval(everySeconds: secs)
                case "fixed_time":
                    guard let hour = params["hour"] as? Int, let minute = params["minute"] as? Int else {
                        return fail("fixed_time requires hour and minute.")
                    }
                    schedule = .fixedTime(hour: hour, minute: minute, weekdays: params["weekdays"] as? [Int])
                case "webhook": schedule = existing.schedule.webhook.map(OhmTaskSchedule.webhook) ?? .webhook(.init())
                case "once":
                    guard let raw = params["runAt"] as? String,
                        let date = Self.isoFormatter.date(from: raw)
                    else { return fail("once requires ISO-8601 runAt.") }
                    schedule = .once(runAt: date)
                default:
                    return fail("scheduleType must be interval, fixed_time, once or webhook.")
                }
            } else {
                schedule = existing.schedule
            }
            let title = (params["title"] as? String) ?? existing.title
            let prompt = (params["prompt"] as? String) ?? existing.prompt
            let workspace = (params["workspacePath"] as? String) ?? existing.workspacePath
            let rawGate = params["gateCommand"] as? String
            let command: String? =
                if let rawGate { rawGate.isEmpty ? nil : rawGate } else { existing.gateCommand }
            if let command, command != existing.gateCommand || workspace != existing.workspacePath {
                let directory = workspace ?? FileManager.default.homeDirectoryForCurrentUser.path
                guard OhmAskTrust.saved.dial != .look else { return fail("Read only mode blocks shell gates.") }
                let approved =
                    OhmAskTrust.saved.permissions.hasFullAccess
                    ? false
                    : await approves(
                        AgentApprovalRequest(
                            toolName: "schedule_task", domain: "",
                            actionSummary: "Update scheduled shell command in \(directory)\n\(command)",
                            reversibility: .irreversible, detail: prompt, kind: .command))
                let current = OhmAskTrust.saved.permissions
                guard
                    ScheduledTaskGatePolicy().allows(
                        isPrivate: !bridge.spaces().contains { $0.id == existing.ownerSpaceID },
                        readOnly: current.mode == .look, fullAccess: current.hasFullAccess, approved: approved)
                else { return fail("Gate command not approved.") }
            }
            do {
                let updated = try store.update(
                    id: id, ownerThreadID: existing.ownerThreadID, ownerSpaceID: existing.ownerSpaceID
                ) { task in
                    task.title = title
                    task.prompt = prompt
                    task.schedule = schedule
                    task.providerID = modelChoice.providerID
                    task.modelID = modelChoice.modelID
                    task.effortID = modelChoice.effortID
                    task.gateCommand = command
                    task.workspacePath = workspace
                    if let timeout = params["gateTimeoutSeconds"] as? Int { task.gateTimeoutSeconds = timeout }
                    if let busy = params["skipIfBusy"] as? Bool { task.skipIfBusy = busy }
                    if let quiet = params["notifyOnlyIfActionNeeded"] as? Bool { task.notifyOnlyIfActionNeeded = quiet }
                    if let enabled = params["enabled"] as? Bool { task.enabled = enabled }
                    if let fresh = params["freshSession"] as? Bool { task.freshSession = fresh }
                }
                let base = await store.webhookServer?.publicBaseURL()
                return ["ok": true, "task": store.reply(for: updated, publicBase: base), "id": updated.id.uuidString]
            } catch { return fail(error.localizedDescription) }
        case "pause", "resume", "delete", "run_now":
            guard let rawID = params["id"] as? String, let id = UUID(uuidString: rawID) else {
                return fail("Missing or invalid task UUID.")
            }
            guard let store = liveScheduledTaskStore(activateIfPersisted: true),
                let existing = store.allTasks().first(where: { $0.id == id }), isVisible(existing)
            else {
                return fail("Scheduled task not found.")
            }
            do {
                switch verb {
                case "pause":
                    let updated = try store.pause(
                        id: id, ownerThreadID: existing.ownerThreadID, ownerSpaceID: existing.ownerSpaceID)
                    return ["ok": true, "task": OhmJSON.object(updated)]
                case "resume":
                    let updated = try store.resume(
                        id: id, ownerThreadID: existing.ownerThreadID, ownerSpaceID: existing.ownerSpaceID)
                    return ["ok": true, "task": OhmJSON.object(updated)]
                case "delete":
                    try store.delete(
                        id: id, ownerThreadID: existing.ownerThreadID, ownerSpaceID: existing.ownerSpaceID)
                    return ["ok": true, "deleted": id.uuidString]
                case "run_now":
                    let status = try await store.runNow(
                        id: id, ownerThreadID: existing.ownerThreadID, ownerSpaceID: existing.ownerSpaceID)
                    let note = store.task(
                        id: id, ownerThreadID: existing.ownerThreadID, ownerSpaceID: existing.ownerSpaceID)?
                        .lastStatusNote
                    return ["ok": true, "status": status.rawValue, "lastStatusNote": note ?? ""]
                default:
                    return fail("Unknown schedule action '\(verb)'.")
                }
            } catch { return fail(error.localizedDescription) }
        default:
            return fail("Unknown schedule action '\(verb)'.")
        }
    }

    private func controlThread(_ params: [String: Any]) async -> [String: Any] {
        func fail(_ error: String) -> [String: Any] { ["ok": false, "error": error] }
        let verb = (params["verb"] as? String) ?? "list"
        switch verb {
        case "list":
            guard let ask = application.intelligence?.ask else { return ["ok": true, "threads": [] as [Any]] }
            do {
                let req = AgentThreadListRequest(
                    mac: params["mac"] as? String, query: params["query"] as? String,
                    includeSubagents: (params["includeSubagents"] as? Bool) ?? false,
                    limit: (params["limit"] as? Int) ?? 25)
                let res = try ask.orchestratorThreadList(req)
                return ["ok": true, "threads": OhmJSON.object(res.threads)]
            } catch { return fail(error.localizedDescription) }
        case "read":
            guard let rawID = params["threadId"] as? String, let threadID = UUID(uuidString: rawID) else {
                return fail("Missing or invalid threadId.")
            }
            guard let ask = application.intelligence?.ask else { return fail("Agents are unavailable.") }
            do {
                let res = try ask.orchestratorThreadRead(threadID: threadID, maxTurns: params["maxTurns"] as? Int)
                return ["ok": true, "thread": OhmJSON.object(res)]
            } catch { return fail(error.localizedDescription) }
        case "send":
            guard let rawID = params["threadId"] as? String, let threadID = UUID(uuidString: rawID) else {
                return fail("Missing or invalid threadId.")
            }
            guard let message = params["message"] as? String,
                !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return fail("Message cannot be empty.") }
            guard let ask = application.intelligence?.ask else { return fail("Agents are unavailable.") }
            let mode = (params["mode"] as? String).flatMap(AgentThreadSendMode.init(rawValue:)) ?? .auto
            do {
                let res = try ask.orchestratorThreadSend(
                    AgentThreadSendRequest(threadId: threadID, message: message, mode: mode))
                return ["ok": true, "result": OhmJSON.object(res)]
            } catch { return fail(error.localizedDescription) }
        case "launch":
            guard let message = params["message"] as? String,
                !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return fail("Message cannot be empty.") }
            let ask = application.ohm.activate().ask
            let bridge = OhmOhmBrowserBridge(application: application)
            let visibleSpaces = Set(bridge.spaces().map(\.id))
            let spaceID = bridge.activeBrowser?.shownSpace.flatMap {
                visibleSpaces.contains($0.id) ? $0.id : nil
            }
            let rawFolder = (params["folder"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var workspacePath: String?
            if let rawFolder, !rawFolder.isEmpty {
                guard let canonical = OhmWorkspaceService.validatedWorkspaceDirectory(rawFolder) else {
                    return fail("Folder '\(rawFolder)' is not an allowed directory on this Mac.")
                }
                let starting = ask.startingFolder(in: spaceID).flatMap {
                    OhmWorkspaceService.validatedWorkspaceDirectory($0)
                }
                if starting != canonical {
                    let folderName = URL(filePath: canonical).lastPathComponent
                    let ok = await confirmDeviceControl(
                        summary: String(localized: "Start a chat in folder “\(folderName)”"),
                        site: canonical, isUndoable: true, opensMac: true)
                    guard ok else { return fail("Cancelled in Ohm.") }
                    guard let approved = await OhmWorkspaceService().approveUserSelectedFolder(canonical) else {
                        return fail("Folder '\(rawFolder)' could not be approved on this Mac.")
                    }
                    workspacePath = approved
                } else {
                    workspacePath = canonical
                }
            }
            let thread = ask.startThread(in: spaceID, workspacePath: workspacePath, select: false)
            if workspacePath != nil {
                ask.update(thread.id, touch: false, content: false) { $0.isFolderAgents = true }
            }
            ask.send(message, in: thread.id, clearsPendingAttachments: false)
            return [
                "ok": true, "threadId": thread.id.uuidString, "title": thread.title, "status": "running",
            ]
        default:
            return fail("Unknown thread action '\(verb)'.")
        }
    }

    /// Asks before the command line changes sync or linked devices; `opensMac` always prompts.
    func confirmDeviceControl(
        summary: String, site: String = String(localized: "Linked Devices"), isUndoable: Bool = true,
        opensMac: Bool = false
    ) async -> Bool {
        if !opensMac, OhmAskTrust.saved.dial == .handsFree { return true }
        return await askApproval(
            BrowserAgentAction(
                agentName: String(localized: "Command Line"), summary: summary, site: site, isUndoable: isUndoable))
    }

    private static func peerReply(
        _ peer: BrowserLinkedDevice, bridge: OhmDeviceLinkBridge, full: Bool
    ) -> [String: Any] {
        var row: [String: Any] = [
            "id": peer.id.uuidString, "name": peer.name, "isMac": peer.isMac,
            "access": peer.access.rawValue, "isReachable": peer.isReachable,
        ]
        if full {
            row["isConnected"] = peer.isConnected
            row["pairedAt"] = isoFormatter.string(from: peer.pairedAt)
            row["lastSeenAt"] = isoFormatter.string(from: peer.lastSeenAt)
        }
        if let route = bridge.activeRouteKind(for: peer.id) { row["activeRoute"] = route.rawValue }
        return row
    }

    private func deviceStatusReply() async -> [String: Any] {
        var reply: [String: Any] = [
            "ok": true, "source": "ohm-app", "pid": Int(getpid()),
            "sync": application.sync.choice.syncs, "syncStatus": application.sync.state.text ?? "",
        ]
        guard let link = application.intelligence?.deviceLink else {
            reply.merge([
                "host": Host.current().localizedName ?? "This Mac", "isHosting": false,
                "hostingConfigured": UserDefaults.standard.bool(forKey: DeviceLinkSessionStore.hostingPreferenceKey),
                "pairedCount": 0, "paired": [] as [Any],
            ]) { $1 }
            return reply
        }
        let id = await link.bridge.identity()
        reply.merge([
            "host": id.name, "deviceID": id.deviceID.uuidString, "fingerprint": id.shortFingerprint,
            "isHosting": link.isHosting, "pairedCount": link.paired.count,
            "paired": link.paired.map { Self.peerReply($0, bridge: link.bridge, full: true) },
        ]) { $1 }
        if let port = link.listeningPort { reply["listeningPort"] = Int(port) }
        return reply
    }

    private func dispatchDeviceControl(action: String, params: [String: Any]) async -> [String: Any] {
        func fail(_ error: String) -> [String: Any] { ["ok": false, "error": error] }
        func confirm(_ summary: String, isUndoable: Bool = true, opensMac: Bool = false) async -> [String: Any]? {
            let ok = await confirmDeviceControl(summary: summary, isUndoable: isUndoable, opensMac: opensMac)
            return ok ? nil : fail("Cancelled in Ohm.")
        }
        // `status` never wakes Device Link if it has not been activated yet.
        if action == "status" { return await deviceStatusReply() }

        let deviceLink = application.ohm.activate().deviceLink
        func withPort(_ base: [String: Any]) -> [String: Any] {
            var reply = base
            if let port = deviceLink.listeningPort { reply["listeningPort"] = Int(port) }
            return reply
        }
        func toggle(_ current: Bool, on: String, off: String, apply: (Bool) async -> Void) async -> [String: Any]? {
            guard let enabled = params["enabled"] as? Bool else { return fail("Missing boolean 'enabled'.") }
            if enabled != current {
                if let err = await confirm(enabled ? on : off, opensMac: enabled) { return err }
                await apply(enabled)
            }
            return nil
        }
        switch action {
        case "host":
            let on = String(localized: "Let other devices connect to this Mac")
            let off = String(localized: "Stop letting other devices connect to this Mac")
            if let err = await toggle(
                deviceLink.isHosting, on: on, off: off, apply: { await deviceLink.setHosting($0) })
            {
                return err
            }
            return withPort(["ok": true, "isHosting": deviceLink.isHosting])
        case "passwords":
            guard let counts = await application.vault.counts() else { return fail("The Keychain didn’t answer.") }
            return [
                "ok": true, "syncs": PasswordSync.isOn, "summary": counts.summary,
                "passwords": counts.passwords.reply, "codes": counts.codes.reply, "passkeys": counts.passkeys.reply,
            ]
        case "sync":
            let on = String(localized: "Turn on Sync, so Spaces, tabs and history stay the same on your devices")
            let off = String(localized: "Turn off Sync on this Mac")
            if let err = await toggle(
                application.sync.choice.syncs, on: on, off: off, apply: { application.sync.setOn($0) })
            {
                return err
            }
            return ["ok": true, "sync": application.sync.choice.syncs, "syncStatus": application.sync.state.text ?? ""]
        case "pair":
            if let raw = (params["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                let host =
                    URL(string: raw).flatMap { OhmDeviceLinkBridge.inviteHostName(from: $0) }
                    ?? String(localized: "another Mac")
                let msg = String(
                    localized: "Connect to “\(host)”, sync, and give each full access to the other’s tabs and Agents")
                if let err = await confirm(msg, isUndoable: false, opensMac: true) { return err }
                do {
                    let device = try await deviceLink.link(using: raw)
                    return ["ok": true, "device": Self.peerReply(device, bridge: deviceLink.bridge, full: false)]
                } catch { return fail(error.localizedDescription) }
            }
            let access: BrowserDeviceLinkAccess =
                (params["access"] as? String) == BrowserDeviceLinkAccess.tabsOnly.rawValue ? .tabsOnly : .askAndTabs
            let prompt = String(localized: "Make a link that connects another device to this Mac")
            if let err = await confirm(prompt, opensMac: true) { return err }
            if !deviceLink.isHosting {
                guard params["autoHost"] as? Bool == true else {
                    return fail("This Mac isn’t letting other devices connect. Run `ohm devices host --on` first.")
                }
                await deviceLink.setHosting(true)
            }
            guard let invite = await deviceLink.makeInvite(access: access) else {
                return fail("Couldn’t make an invite link.")
            }
            return withPort([
                "ok": true, "url": invite.url.absoluteString,
                "expiresAt": Self.isoFormatter.string(from: invite.expiresAt), "access": access.rawValue,
            ])
        case "access", "revoke", "tabs", "open", "send", "steer", "stop", "tool": break
        default: return fail("Unknown device control action '\(action)'.")
        }

        let target = params["device"] as? String ?? ""
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = deviceLink.paired.filter { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        let identified = UUID(uuidString: trimmed).flatMap { id in deviceLink.paired.first { $0.id == id } }
        guard identified != nil || named.count < 2 else {
            return fail("\(named.count) linked devices are named '\(target)'. Use an ID from `ohm devices list`.")
        }
        guard let peer = identified ?? named.first else { return fail("No linked device named '\(target)'.") }

        switch action {
        case "access":
            guard let rawAccess = params["access"] as? String else { return fail("Missing access ('tabs' or 'ask').") }
            let map: [String: BrowserDeviceLinkAccess] = [
                "tabs": .tabsOnly, "tabsonly": .tabsOnly, "tabs-only": .tabsOnly,
                "ask": .askAndTabs, "askandtabs": .askAndTabs, "ask+tabs": .askAndTabs,
            ]
            guard let access = map[rawAccess.lowercased()] else {
                return fail("Unknown access '\(rawAccess)'. Use 'tabs' or 'ask'.")
            }
            if access != peer.access {
                let summary =
                    access == .askAndTabs
                    ? String(localized: "Let “\(peer.name)” run Agents on this Mac and answer for you")
                    : String(localized: "Let “\(peer.name)” only see tabs and read Agents")
                if let err = await confirm(summary, opensMac: access == .askAndTabs) { return err }
                guard await deviceLink.setAccess(access, for: peer.id) else {
                    return fail(deviceLink.problem ?? "Failed to save Device Link change.")
                }
            }
            return ["ok": true, "device": peer.name, "access": access.rawValue]
        case "revoke":
            if let err = await confirm(String(localized: "Remove linked device “\(peer.name)”")) { return err }
            guard await deviceLink.revoke(peer.id) else {
                return fail(deviceLink.problem ?? "Failed to save Device Link change.")
            }
            return ["ok": true, "revoked": peer.id.uuidString, "name": peer.name]
        case "tabs":
            do {
                let rows: [[String: Any]] = try await deviceLink.tabs(on: peer.id).map {
                    [
                        "id": $0.id.uuidString, "title": $0.title, "urlString": $0.address,
                        "spaceName": $0.spaceName, "isActive": $0.isActive,
                    ]
                }
                return ["ok": true, "tabs": rows]
            } catch { return fail(error.localizedDescription) }
        case "open":
            guard let urlString = params["url"] as? String else { return fail("Missing url.") }
            if let err = await confirm(String(localized: "Send a tab to “\(peer.name)”")) { return err }
            do {
                try await deviceLink.bridge.sendTab(address: urlString, title: nil, to: peer.id)
                return ["ok": true]
            } catch { return fail(error.localizedDescription) }
        case "tool":
            guard let tool = (params["tool"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !tool.isEmpty
            else { return fail("Missing tool name.") }
            guard BrowserToolsLinkCapability.allowedTools.contains(tool) else {
                return fail("Tool '\(tool)' can’t be run on a linked device.")
            }
            let rawArgs = params["arguments"] as? [String: Any] ?? [:]
            let decodedArgs: [String: JSONValue]
            if rawArgs.isEmpty {
                decodedArgs = [:]
            } else {
                do {
                    let data = try JSONSerialization.data(withJSONObject: rawArgs)
                    decodedArgs = try JSONDecoder().decode([String: JSONValue].self, from: data)
                } catch {
                    return fail("Invalid arguments for '\(tool)': \(error.localizedDescription)")
                }
            }
            let request = BrowserToolRequest(tool: tool, arguments: decodedArgs)
            let unsupported = "Unsupported device capability: \(BrowserToolsLinkCapability.capabilityID)"
            do {
                let toolReply = try await deviceLink.bridge.runBrowserTool(request, on: peer.id)
                if toolReply.isError {
                    let message =
                        (OhmJSON.parseObject(toolReply.contentJSON)?["error"] as? String)
                        ?? (toolReply.contentJSON.isEmpty
                            ? "\(tool) failed on \(peer.name)." : toolReply.contentJSON)
                    return ["ok": false, "isError": true, "contentJSON": toolReply.contentJSON, "error": message]
                }
                return ["ok": true, "isError": false, "contentJSON": toolReply.contentJSON]
            } catch {
                if error.localizedDescription.localizedCaseInsensitiveContains(unsupported) {
                    return fail("Open Ohm on \(peer.name) to drive its tabs.")
                }
                return fail(error.localizedDescription)
            }
        case "stop":
            do {
                guard let raw = params["sessionID"] as? String, let sessionID = UUID(uuidString: raw) else {
                    return fail("Missing or invalid sessionID.")
                }
                if let err = await confirm(String(localized: "Stop a session on “\(peer.name)”")) { return err }
                let turnID = params["turnID"] as? String
                return [
                    "ok": try await deviceLink.bridge.call(peer.id) {
                        try await $0.stopChatSession(sessionID, turnID: turnID)
                    }
                ]
            } catch { return fail(error.localizedDescription) }
        default:
            do {
                guard let prompt = params["prompt"] as? String, !prompt.isEmpty else { return fail("Missing prompt.") }
                var sessionID: UUID?
                if let raw = params["sessionID"] as? String {
                    guard let parsed = UUID(uuidString: raw) else { return fail("Invalid session ID '\(raw)'.") }
                    sessionID = parsed
                } else if action == "steer" {
                    return fail("Missing sessionID for steer.")
                }
                let summary =
                    action == "steer"
                    ? String(localized: "Steer a session on “\(peer.name)”")
                    : String(localized: "Send a message to “\(peer.name)”")
                if let err = await confirm(summary) { return err }
                let request = RemoteChatSendRequest(
                    sessionID: sessionID, prompt: prompt, steer: action == "steer",
                    workspacePath: params["cwd"] as? String)
                let detail = try await deviceLink.bridge.call(peer.id) { try await $0.sendChatMessage(request) }
                return ["ok": true, "session": OhmJSON.object(detail)]
            } catch { return fail(error.localizedDescription) }
        }
    }
}
