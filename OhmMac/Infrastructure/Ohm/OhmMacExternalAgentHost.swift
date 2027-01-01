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
        let run: MCPAgentRun?
        private var repl: OhmJSREPL?
        private let artifacts: URL

        init(bridge: OhmOhmBrowserBridge, memory: MemoryVault?, artifacts: URL, run: MCPAgentRun?) {
            self.bridge = bridge
            self.artifacts = artifacts
            self.run = run
            dispatcher = AgentToolDispatcher(
                bridge: bridge, memoryVault: memory, artifactsDirectory: artifacts,
                allowedToolNames: AgentToolCatalog.mcpToolNames(for: run))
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

    private struct Refusal: LocalizedError {
        let errorDescription: String?

        init(_ reason: String) { errorDescription = reason }
    }

    // MARK: - Static Variables

    private static let sharedCLIAgentID = UUID(uuidString: "00000000-0000-4000-8000-00000000c111")!
    private static let artifactsMarkerName = ".ohm-artifacts"
    private nonisolated(unsafe) static let isoFormatter = ISO8601DateFormatter()
    static let enabledKey = "ohm.cli.isEnabled"
    static var isEnabled: Bool { wantedSocket != nil }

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
                Task.detached(priority: .utility) { OhmConnectedAgents.keepUp() }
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
                return await self.handleControl(action: action, rawJSON: rawJSON)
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
        for id in clients.keys { await release(id)?.value }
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

    /// Stops every command line agent, and returns once the subagents of their runs are gone as well.
    func stopAgents() async {
        guard let server, !server.isStopped else { return }
        server.stopAllClients()
        approvals.dismissAll()
        let runs = clients.compactMap { id, client in
            Task {
                await client.dispatcher.stopComputerUse()
                await client.dispatcher.endComputerUse()
            }
            return release(id)
        }
        application.stackedWindowIDs.lazy.compactMap(application.windowCoordinator.existingModel).first?.chrome
            .showNotice(
                BrowserNotice(
                    message: String(localized: "Command Line Agents Stopped"), systemImage: "stop.circle",
                    action: BrowserNoticeAction(title: String(localized: "Let Them Continue")) { [weak self] in
                        self?.letAgentsContinue()
                    }))
        for run in runs { await run.value }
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
        let isIsolated =
            BrowserLaunchEnvironment.current.requiresIsolation
            && ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == nil
        let client = Client(
            bridge: bridge, memory: isIsolated ? nil : memory.vault, artifacts: artifacts, run: identity.run)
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
        await client.dispatcher.setREPLEvaluator { [weak client] code, policy, timeoutSeconds in
            guard let client else { throw AgentDispatchError.replUnavailable }
            return try await client.run(
                code, policy, isOneCommand: identity.isOneCommand, timeoutSeconds: timeoutSeconds)
        }
        if let run = identity.run {
            await client.dispatcher.setOrchestrationHost(
                application.ohm.activate().ask.orchestrationHost(
                    for: run, in: identity.spaceID ?? shownSpaceID,
                    mayStart: { [weak self] in
                        await self?.letsSubagents(workIn: $0) ?? false
                    }))
        }
        return client.dispatcher
    }

    /// The Space on screen, unless agents have no business there.
    private var shownSpaceID: UUID? {
        let bridge = OhmOhmBrowserBridge(application: application)
        let visible = Set(bridge.spaces().map(\.id))
        return bridge.activeBrowser?.shownSpace.flatMap { visible.contains($0.id) ? $0.id : nil }
    }

    /// Asks for a folder or skills the person hasn't approved yet. A yes lasts as long as the run.
    private func letsSubagents(workIn folders: [String]) async -> Bool {
        let approved = UserDefaultsWorkspaceApprovalStore().approvedPaths()
        guard OhmAskTrust.saved.dial != .handsFree, let folder = folders.first, !approved.isSuperset(of: folders) else {
            return true
        }
        let place = (folder as NSString).abbreviatingWithTildeInPath
        let skills = folders.dropFirst().joined(separator: ", ")
        let summary =
            skills.isEmpty
            ? String(localized: "Let a command line agent start subagents in folder “\(place)” until it ends")
            : String(
                localized:
                    "Let a command line agent start subagents in folder “\(place)” until it ends, and read \(skills)")
        // Without a site there is no "Always allow", which the run's end would break.
        return await askApproval(
            BrowserAgentAction(agentName: askingAgent, summary: summary, site: "", isUndoable: true))
    }

    /// Lets go of a connection, and of its run with the last one of that, which has ended with the task.
    @discardableResult
    private func release(_ id: UUID) -> Task<Void, Never>? {
        guard let client = clients.removeValue(forKey: id) else { return nil }
        client.end()
        guard let run = client.run, !clients.values.contains(where: { $0.run?.id == run.id }) else { return nil }
        return application.intelligence?.ask.runEnded(run.id)
    }

    private func releaseDisconnectedClients() {
        let connected = Set(server?.connectedClients.map(\.id) ?? [])
        for (id, client) in clients where !connected.contains(id) {
            Task { await client.dispatcher.endComputerUse() }
            release(id)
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

    private func askApproval(_ action: BrowserAgentAction) async -> Bool {
        let question = Question()
        return await withTaskCancellationHandler {
            await approvals.allows(action, for: ObjectIdentifier(question))
        } onCancel: {
            Task { @MainActor [approvals] in approvals.withdraw(ObjectIdentifier(question)) }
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
        if request.computer != nil {
            switch OhmAskTrust.saved.decision(on: request) {
            case .allow: return true
            case .block: return false
            case .ask: break
            }
        }
        let action = BrowserAgentAction(
            agentName: askingAgent,
            summary: request.computer?.agentPrompt
                ?? [request.actionSummary, request.reason].compactMap(\.self)
                .joined(separator: "\n\n"),
            site: request.domain, isUndoable: request.proposedAction.tier < .tier2Irreversible)
        let isAllowed = await askApproval(action)
        if isAllowed, let question = request.computer { ComputerAppGrants.saved.allowInChat(question) }
        return isAllowed
    }

    // MARK: - Actions - Sync and linked devices

    /// What `ohm` asks of the app itself. Whatever it can't do is told as an error.
    private func handleControl(action: String, rawJSON: String) async -> String {
        let params = OhmJSON.parseObject(rawJSON) ?? [:]
        do {
            guard !isStopped else { throw Refusal(OhmMCPProtocol.stoppedByUserMessage) }
            let reply =
                switch action {
                case "adblock": try await controlAdBlocker(params)
                case "schedule": try await controlSchedule(params)
                case "thread": try await controlThread(params)
                case "status": await deviceStatusReply()  // Never wakes Device Link.
                default: try await controlDevices(action, params)
                }
            return OhmJSON.string(["ok": true].merging(reply) { $1 })
        } catch { return OhmJSON.string(["ok": false, "error": error.localizedDescription]) }
    }

    private var scheduledTasks: OhmScheduledTaskStore? {
        if let existing = application.intelligence?.ask.scheduledTaskStore { return existing }
        let attributes = try? FileManager.default.attributesOfItem(atPath: OhmScheduledTaskStore.defaultStoreURL.path)
        guard let size = (attributes?[.size] as? NSNumber)?.uint64Value, size > 2 else { return nil }
        return application.ohm.activate().ask.scheduledTaskStore
    }

    private func controlSchedule(_ params: [String: Any]) async throws -> [String: Any] {
        let verb = params["verb"] as? String ?? "list"
        let bridge = OhmOhmBrowserBridge(application: application)
        guard verb != "create" else { return try await createSchedule(params, in: bridge) }
        let spaceIDs = Set(bridge.spaces().map(\.id))
        guard let store = scheduledTasks else {
            guard verb == "list" else { throw Refusal("Scheduled task not found.") }
            return ["tasks": [] as [Any]]
        }
        let tasks = store.allTasks().filter { task in
            if let spaceID = task.ownerSpaceID, !spaceIDs.contains(spaceID) { return false }
            guard let ask = application.intelligence?.ask, let thread = task.boundThreadID.flatMap(ask.threadMetadata)
            else { return true }
            return ask.isVisible(thread)
        }
        func reply(_ task: OhmScheduledTask) async -> [String: Any] {
            let base = await store.webhookServer?.publicBaseURL()
            return ["task": store.reply(for: task, publicBase: base), "id": task.id.uuidString]
        }
        if verb == "list" {
            let base = await store.webhookServer?.publicBaseURL()
            return ["tasks": tasks.map { store.reply(for: $0, publicBase: base) }]
        }
        let id = try Self.id("id", in: params)
        guard let existing = tasks.first(where: { $0.id == id }) else { throw Refusal("Scheduled task not found.") }
        let (owner, space) = (existing.ownerThreadID, existing.ownerSpaceID)
        switch verb {
        case "update":
            let schedule = try AgentToolDispatcher.parseTaskSchedule(params, existing: existing.schedule)
            let model = try await scheduleModel(params, existing: existing)
            let workspace = params["workspacePath"] as? String ?? existing.workspacePath
            var changed = existing
            changed.change(by: params, schedule: schedule, workspace: workspace, model: model)
            if changed.gateCommand != existing.gateCommand || workspace != existing.workspacePath {
                try await approveGate(of: changed, verb: "Update", in: bridge)
            }
            return await reply(
                try store.update(id: id, ownerThreadID: owner, ownerSpaceID: space) {
                    $0.change(by: params, schedule: schedule, workspace: workspace, model: model)
                })
        case "pause": return await reply(try store.pause(id: id, ownerThreadID: owner, ownerSpaceID: space))
        case "resume": return await reply(try store.resume(id: id, ownerThreadID: owner, ownerSpaceID: space))
        case "delete":
            try store.delete(id: id, ownerThreadID: owner, ownerSpaceID: space)
            return ["deleted": id.uuidString]
        case "run_now":
            let status = try await store.runNow(id: id, ownerThreadID: owner, ownerSpaceID: space)
            let note = store.task(id: id, ownerThreadID: owner, ownerSpaceID: space)?.lastStatusNote
            return ["status": status.rawValue, "lastStatusNote": note ?? ""]
        default: throw Refusal("Unknown schedule action '\(verb)'.")
        }
    }

    private func createSchedule(
        _ params: [String: Any], in bridge: OhmOhmBrowserBridge
    ) async throws -> [String: Any] {
        guard let title = params["title"] as? String, !title.isEmpty, let prompt = params["prompt"] as? String,
            !prompt.isEmpty
        else { throw Refusal("schedule create requires title and prompt.") }
        let schedule = try AgentToolDispatcher.parseTaskSchedule(params)
        let (shown, spaces) = (bridge.activeBrowser?.shownSpace?.id, bridge.spaces())
        if let shown, !spaces.contains(where: { $0.id == shown }) {
            throw Refusal("Switch to an unlocked, non-private Space before creating a scheduled task.")
        }
        guard let spaceID = shown ?? bridge.workingSpace?.id ?? spaces.first?.id else {
            throw Refusal("No unlocked, non-private Space is available for this scheduled task.")
        }
        let model = try await scheduleModel(params)
        let ask = application.ohm.activate().ask
        var bound: BrowserAskThread?
        if params["threadID"] != nil {
            bound = (try? Self.id("threadID", in: params)).flatMap(ask.visibleThread)
            guard let bound, bound.spaceID == spaceID, bound.hostDeviceID == nil, !bound.isDelegatedChild,
                !ask.touchesPrivateSpace(bound)
            else { throw Refusal("Choose a visible local thread in this Space.") }
        }
        var task = OhmScheduledTask(
            title: title, prompt: prompt, schedule: schedule, boundThreadID: bound?.id, ownerSpaceID: spaceID,
            freshSession: bound == nil)
        task.change(
            by: params, schedule: schedule, workspace: params["workspacePath"] as? String ?? bound?.workspacePath,
            model: model)
        guard bound != nil || task.freshSession else { throw Refusal("Choose a thread or start a fresh session.") }
        if task.gateCommand != nil {
            try await approveGate(of: task, verb: "Run", in: bridge)
        } else if !schedule.isOnce, OhmAskTrust.saved.dial == .ask {
            try await confirm("Create recurring scheduled task “\(title)”", site: String(localized: "Scheduled Tasks"))
        }
        guard let store = ask.scheduledTaskStore, !Task.isCancelled, !isStopped else {
            throw Refusal("Couldn’t activate the scheduled task store.")
        }
        try ask.checkScheduledWake(task, checkBusy: false)
        let created = try store.create(task)
        let base = await store.webhookServer?.publicBaseURL()
        return ["task": store.reply(for: created, publicBase: base), "id": created.id.uuidString]
    }

    private func scheduleModel(
        _ params: [String: Any], existing: OhmScheduledTask? = nil
    ) async throws -> OhmScheduledTask.ModelSelection {
        let ask = application.ohm.activate().ask
        if ask.runsLocally, ask.providers.isEmpty { await ask.refreshProviders() }
        let macs = ask.orchestratorCapabilities(for: UUID(), search: nil).macs
        return try OhmScheduledTask.resolveModel(
            provider: params["provider"] as? String, model: params["model"] as? String,
            effort: params["effort"] as? String, existing: existing,
            in: macs.first(where: \.isLocal)?.providers ?? [])
    }

    /// Asks before `task` may run its shell command, when it has one.
    private func approveGate(
        of task: OhmScheduledTask, verb: String, in bridge: OhmOhmBrowserBridge
    ) async throws {
        guard let command = task.gateCommand else { return }
        let directory = task.workspacePath ?? FileManager.default.homeDirectoryForCurrentUser.path
        guard OhmAskTrust.saved.dial != .look else { throw Refusal("Read only mode blocks shell gates.") }
        var isApproved = false
        if !OhmAskTrust.saved.permissions.hasFullAccess {
            isApproved = await approves(
                AgentApprovalRequest(
                    toolName: "schedule_task", domain: "",
                    actionSummary: "\(verb) scheduled shell command in \(directory)\n\(command)",
                    reversibility: .irreversible, detail: task.prompt, kind: .command))
        }
        let current = OhmAskTrust.saved.permissions
        guard
            ScheduledTaskGatePolicy().allows(
                isPrivate: !bridge.spaces().contains { $0.id == task.ownerSpaceID }, readOnly: current.mode == .look,
                fullAccess: current.hasFullAccess, approved: isApproved)
        else { throw Refusal("Gate command not approved.") }
    }

    private static func id(_ key: String, in params: [String: Any]) throws -> UUID {
        guard let id = (params[key] as? String).flatMap(UUID.init(uuidString:)) else {
            throw Refusal("Missing or invalid \(key).")
        }
        return id
    }

    private static func text(_ key: String, in params: [String: Any]) throws -> String {
        guard let text = params[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Refusal("Missing \(key).")
        }
        return text
    }

    private func controlThread(_ params: [String: Any]) async throws -> [String: Any] {
        let verb = params["verb"] as? String ?? "list"
        if verb == "launch" { return try await launchThread(params) }
        guard let ask = application.intelligence?.ask else {
            guard verb == "list" else { throw Refusal("Agents are unavailable.") }
            return ["threads": [] as [Any]]
        }
        switch verb {
        case "list":
            let request = AgentThreadListRequest(
                mac: params["mac"] as? String, query: params["query"] as? String,
                includeSubagents: params["includeSubagents"] as? Bool ?? false, limit: params["limit"] as? Int ?? 25)
            return ["threads": OhmJSON.object(try ask.orchestratorThreadList(request).threads)]
        case "read":
            let thread = try ask.orchestratorThreadRead(
                threadID: Self.id("threadId", in: params), maxTurns: params["maxTurns"] as? Int)
            return ["thread": OhmJSON.object(thread)]
        case "send":
            let request = AgentThreadSendRequest(
                threadId: try Self.id("threadId", in: params), message: try Self.text("message", in: params),
                mode: (params["mode"] as? String).flatMap(AgentThreadSendMode.init(rawValue:)) ?? .auto)
            return ["result": OhmJSON.object(try ask.orchestratorThreadSend(request))]
        default: throw Refusal("Unknown thread action '\(verb)'.")
        }
    }

    private func launchThread(_ params: [String: Any]) async throws -> [String: Any] {
        let message = try Self.text("message", in: params)
        var workspacePath: String?
        if let folder = try? Self.text("folder", in: params).trimmingCharacters(in: .whitespacesAndNewlines) {
            guard let canonical = OhmWorkspaceService.validatedWorkspaceDirectory(folder) else {
                throw Refusal("Folder '\(folder)' is not an allowed directory on this Mac.")
            }
            let folderName = URL(filePath: canonical).lastPathComponent
            try await confirm(
                String(localized: "Start a chat in folder “\(folderName)”"), site: canonical, opensMac: true)
            workspacePath = await OhmWorkspaceService().approveUserSelectedFolder(canonical)
            guard workspacePath != nil else {
                throw Refusal("Folder '\(folder)' could not be approved on this Mac.")
            }
        }
        let ask = application.ohm.activate().ask
        let thread = ask.startThread(in: shownSpaceID, workspacePath: workspacePath, select: false)
        if workspacePath != nil { ask.update(thread.id, touch: false, content: false) { $0.isFolderAgents = true } }
        ask.send(message, in: thread.id, clearsPendingAttachments: false)
        return ["threadId": thread.id.uuidString, "title": thread.title, "status": "running"]
    }

    /// Asks before the command line changes sync or linked devices; `opensMac` always prompts.
    func confirm(
        _ summary: String, site: String = String(localized: "Linked Devices"), isUndoable: Bool = true,
        opensMac: Bool = false
    ) async throws {
        if !opensMac, OhmAskTrust.saved.dial == .handsFree { return }
        let action = BrowserAgentAction(
            agentName: String(localized: "Command Line"), summary: summary, site: site, isUndoable: isUndoable)
        guard await askApproval(action) else { throw Refusal("Cancelled in Ohm.") }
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
            "source": "ohm-app", "pid": Int(getpid()),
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

    private func controlDevices(_ action: String, _ params: [String: Any]) async throws -> [String: Any] {
        let link = application.ohm.activate().deviceLink
        func withPort(_ reply: [String: Any]) -> [String: Any] {
            link.listeningPort.map { reply.merging(["listeningPort": Int($0)]) { $1 } } ?? reply
        }
        func toggle(_ current: Bool, on: String, off: String, apply: (Bool) async -> Void) async throws {
            guard let enabled = params["enabled"] as? Bool else { throw Refusal("Missing boolean 'enabled'.") }
            guard enabled != current else { return }
            try await confirm(enabled ? on : off, opensMac: enabled)
            await apply(enabled)
        }
        switch action {
        case "host":
            try await toggle(
                link.isHosting, on: String(localized: "Let other devices connect to this Mac"),
                off: String(localized: "Stop letting other devices connect to this Mac"),
                apply: { await link.setHosting($0) })
            return withPort(["isHosting": link.isHosting])
        case "passwords":
            guard let counts = await application.vault.counts() else { throw Refusal("The Keychain didn’t answer.") }
            return [
                "syncs": PasswordSync.isOn, "summary": counts.summary, "passwords": counts.passwords.reply,
                "codes": counts.codes.reply, "passkeys": counts.passkeys.reply,
            ]
        case "sync":
            try await toggle(
                application.sync.choice.syncs,
                on: String(localized: "Turn on Sync, so Spaces, tabs and history stay the same on your devices"),
                off: String(localized: "Turn off Sync on this Mac"), apply: { application.sync.setOn($0) })
            return ["sync": application.sync.choice.syncs, "syncStatus": application.sync.state.text ?? ""]
        case "pair": return withPort(try await pair(params, over: link))
        case "access", "revoke", "tabs", "open", "send", "steer", "stop", "tool": break
        default: throw Refusal("Unknown device control action '\(action)'.")
        }

        let target = params["device"] as? String ?? ""
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let named = link.paired.filter { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        let identified = UUID(uuidString: trimmed).flatMap { id in link.paired.first { $0.id == id } }
        guard identified != nil || named.count < 2 else {
            throw Refusal("\(named.count) linked devices are named '\(target)'. Use an ID from `ohm devices list`.")
        }
        guard let peer = identified ?? named.first else { throw Refusal("No linked device named '\(target)'.") }
        let unsaved = "Failed to save Device Link change."

        switch action {
        case "access":
            let rawAccess = try Self.text("access", in: params)
            let map: [String: BrowserDeviceLinkAccess] = [
                "tabs": .tabsOnly, "tabsonly": .tabsOnly, "tabs-only": .tabsOnly,
                "ask": .askAndTabs, "askandtabs": .askAndTabs, "ask+tabs": .askAndTabs,
            ]
            guard let access = map[rawAccess.lowercased()] else {
                throw Refusal("Unknown access '\(rawAccess)'. Use 'tabs' or 'ask'.")
            }
            if access != peer.access {
                try await confirm(
                    access == .askAndTabs
                        ? String(localized: "Let “\(peer.name)” run Agents on this Mac and answer for you")
                        : String(localized: "Let “\(peer.name)” only see tabs and read Agents"),
                    opensMac: access == .askAndTabs)
                guard await link.setAccess(access, for: peer.id) else { throw Refusal(link.problem ?? unsaved) }
            }
            return ["device": peer.name, "access": access.rawValue]
        case "revoke":
            try await confirm(String(localized: "Remove linked device “\(peer.name)”"))
            guard await link.revoke(peer.id) else { throw Refusal(link.problem ?? unsaved) }
            return ["revoked": peer.id.uuidString, "name": peer.name]
        case "tabs":
            let rows: [[String: Any]] = try await link.tabs(on: peer.id).map {
                [
                    "id": $0.id.uuidString, "title": $0.title, "urlString": $0.address, "spaceName": $0.spaceName,
                    "isActive": $0.isActive,
                ]
            }
            return ["tabs": rows]
        case "open":
            let address = try Self.text("url", in: params)
            try await confirm(String(localized: "Send a tab to “\(peer.name)”"))
            try await link.bridge.sendTab(address: address, title: nil, to: peer.id)
            return [:]
        case "tool": return try await runTool(params, on: peer, over: link)
        case "stop":
            let sessionID = try Self.id("sessionID", in: params)
            try await confirm(String(localized: "Stop a session on “\(peer.name)”"))
            let turnID = params["turnID"] as? String
            return [
                "ok": try await link.bridge.call(peer.id) { try await $0.stopChatSession(sessionID, turnID: turnID) }
            ]
        default:
            let (prompt, steers) = (try Self.text("prompt", in: params), action == "steer")
            let sessionID = steers || params["sessionID"] != nil ? try Self.id("sessionID", in: params) : nil
            try await confirm(
                steers
                    ? String(localized: "Steer a session on “\(peer.name)”")
                    : String(localized: "Send a message to “\(peer.name)”"))
            let request = RemoteChatSendRequest(
                sessionID: sessionID, prompt: prompt, steer: steers, workspacePath: params["cwd"] as? String)
            return [
                "session": OhmJSON.object(try await link.bridge.call(peer.id) { try await $0.sendChatMessage(request) })
            ]
        }
    }

    private func pair(_ params: [String: Any], over link: DeviceLinkSessionStore) async throws -> [String: Any] {
        if let invite = try? Self.text("url", in: params).trimmingCharacters(in: .whitespacesAndNewlines) {
            let host =
                URL(string: invite).flatMap { OhmDeviceLinkBridge.inviteHostName(from: $0) }
                ?? String(localized: "another Mac")
            try await confirm(
                String(
                    localized: "Connect to “\(host)”, sync, and give each full access to the other’s tabs and Agents"),
                isUndoable: false, opensMac: true)
            return ["device": Self.peerReply(try await link.link(using: invite), bridge: link.bridge, full: false)]
        }
        let access = (params["access"] as? String).flatMap(BrowserDeviceLinkAccess.init(rawValue:)) ?? .askAndTabs
        try await confirm(String(localized: "Make a link that connects another device to this Mac"), opensMac: true)
        if !link.isHosting {
            guard params["autoHost"] as? Bool == true else {
                throw Refusal("This Mac isn’t letting other devices connect. Run `ohm devices host --on` first.")
            }
            await link.setHosting(true)
        }
        guard let invite = await link.makeInvite(access: access) else { throw Refusal("Couldn’t make an invite link.") }
        return [
            "url": invite.url.absoluteString, "expiresAt": Self.isoFormatter.string(from: invite.expiresAt),
            "access": access.rawValue,
        ]
    }

    private func runTool(
        _ params: [String: Any], on peer: BrowserLinkedDevice, over link: DeviceLinkSessionStore
    ) async throws -> [String: Any] {
        let tool = try Self.text("tool", in: params).trimmingCharacters(in: .whitespacesAndNewlines)
        guard BrowserToolsLinkCapability.allowedTools.contains(tool) else {
            throw Refusal("Tool '\(tool)' can’t be run on a linked device.")
        }
        let arguments: [String: JSONValue]
        do {
            let data = try JSONSerialization.data(withJSONObject: params["arguments"] as? [String: Any] ?? [:])
            arguments = try JSONDecoder().decode([String: JSONValue].self, from: data)
        } catch { throw Refusal("Invalid arguments for '\(tool)': \(error.localizedDescription)") }
        let reply: BrowserToolReply
        do {
            reply = try await link.bridge.runBrowserTool(
                BrowserToolRequest(tool: tool, arguments: arguments), on: peer.id)
        } catch {
            let unsupported = "Unsupported device capability: \(BrowserToolsLinkCapability.capabilityID)"
            guard error.localizedDescription.localizedCaseInsensitiveContains(unsupported) else { throw error }
            throw Refusal("Open Ohm on \(peer.name) to drive its tabs.")
        }
        var answer: [String: Any] = ["ok": !reply.isError, "isError": reply.isError, "contentJSON": reply.contentJSON]
        if reply.isError {
            answer["error"] =
                OhmJSON.parseObject(reply.contentJSON)?["error"] as? String
                ?? (reply.contentJSON.isEmpty ? "\(tool) failed on \(peer.name)." : reply.contentJSON)
        }
        return answer
    }
}
