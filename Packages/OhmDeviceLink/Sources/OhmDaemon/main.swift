import Darwin
import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink
import OhmDeviceLinkHost
import Synchronization

/// Headless Swift daemon (`ohmd`) for Ohm native multi-Mac support.
/// Hosts `DeviceLinkHostServer` (Bonjour LAN) using the same Keychain identity and `paired.json`
/// store as `Ohm.app`, so linked devices reach this Mac's provider settings, and its tabs through
/// `OhmSocketClient` while Ohm is running. Chats run only in `Ohm.app`.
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
                if reply["ok"] as? Bool == true { return printInviteURL(reply["url"] as? String) }
                log("pairing failed: \(reply["error"] as? String ?? "unknown error")")
            } catch {
                log("pairing request failed: \(error.localizedDescription)")
            }
            exit(1)
        }

        let state = OhmDaemonState(hostNameOverride: hostNameOverride)
        let identity = await state.loadOrCreateIdentity()
        let server = DeviceLinkHostServer(
            identity: identity, transport: LANLinkTransport(identity: identity),
            lookupPeer: { await state.device(fingerprint: $0) }, onPeerPaired: { await state.remember($0) })
        await server.register(
            TabsLinkCapability(
                fetchShareableTabs: { Self.fetchLiveAppTabs() },
                onReceiveSharedTab: { request, _ in Self.openLiveAppTab(urlString: request.urlString) }))
        let relay = DaemonAgentRelay(server: server, hostName: identity.name)
        await server.register(AgentRelayCapability { relay })
        await server.startHosting()

        let pairedWatcher = PairedDevicesWatcher(fileURL: state.pairedURL) {
            Task { await server.refreshPeers() }
        }
        pairedWatcher.start()

        let controlServer = DaemonLocalControl(state: state, identity: identity, server: server)
            .makeSocket(at: serviceManager.controlSocketURL)
        do { try controlServer.start() } catch {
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
        pairedWatcher.stop()
        controlServer.stop()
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

// MARK: - Agent Relay

/// What `ohmd` answers for this Mac: where to reach it and its provider settings. It has no chats.
private struct DaemonAgentRelay: AgentRelayHosting {
    // MARK: - Variables

    let server: DeviceLinkHostServer
    let hostName: String
    private let providerSettings = LocalProviderSettingsService()

    // MARK: - Initializers

    init(server: DeviceLinkHostServer, hostName: String) { (self.server, self.hostName) = (server, hostName) }

    // MARK: - Actions

    func provideRoutes() async -> [LinkRoute] {
        let port = await server.waitUntilListeningPortReady(timeout: .seconds(1))
        return await TailscaleRouteDetector.buildHostRoutes(serviceName: hostName, port: port)
    }

    func fetchProviderSettings(forceRefresh: Bool) async -> RemoteProviderSettingsSnapshot? {
        await Task.detached(priority: .userInitiated) { [providerSettings] in
            providerSettings.latestSnapshot(forceRefresh: forceRefresh).redactedForRemote()
        }.value
    }

    func updateProviderSettings(
        _ patch: RemoteProviderSettingsPatch, from _: PeerContext
    ) async -> RemoteProviderSettingsSnapshot? {
        let localOnlyFields = patch.localOnlyRemoteFields
        guard localOnlyFields.isEmpty else {
            OhmDaemonMain.log("rejected remote update to local-only fields: \(localOnlyFields.joined(separator: ", "))")
            return nil
        }
        guard patch == patch.withoutPermissions else {
            OhmDaemonMain.log("rejected remote update to permissions, which need Ohm open to allow")
            return nil
        }
        do {
            let updated = try await Task.detached(priority: .userInitiated) { [providerSettings] in
                try providerSettings.applyOrThrow(patch)
            }.value
            if let providerID = patch.providerID, patch.affectsRuntime {
                ProviderAuthController.recordCredentialChange(for: providerID)
                HarnessDiscovery.invalidateCache()
            }
            return updated.redactedForRemote()
        } catch {
            OhmDaemonMain.log("failed to persist provider settings: \(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Daemon Persistent Identity & Paired Devices

private actor OhmDaemonState {
    // MARK: - Variables

    nonisolated let pairedURL = DeviceLinkSharedStorage.pairedDevicesURL()
    private let store: PairedDeviceStore
    private let hostNameOverride: String?

    // MARK: - Initializers

    init(hostNameOverride: String?) {
        self.hostNameOverride = hostNameOverride
        store = PairedDeviceStore(url: pairedURL)
    }

    // MARK: - Actions

    func loadOrCreateIdentity() -> DeviceIdentity {
        let hostName = hostNameOverride ?? Host.current().localizedName ?? "Mac"
        let kind: DeviceKind = hostName.localizedCaseInsensitiveContains("book") ? .macBook : .macDesktop
        guard ProcessInfo.processInfo.environment["OHM_ISOLATED_SESSION"] != "1" else {
            return DeviceIdentity(name: "Test Copy", kind: kind, isIsolated: true)
        }
        return DeviceLinkSharedStorage.loadOrCreateIdentity(name: hostName, kind: kind)
    }

    func pairedDevices() -> [LinkedDevice] { store.reload() ? store.devices : [] }

    func device(fingerprint: String) -> LinkedDevice? { store.device(fingerprint: fingerprint) }

    func remember(_ device: LinkedDevice) {
        guard !store.remember(device), let error = store.lastError else { return }
        OhmDaemonMain.log("failed to persist paired devices: \(error.localizedDescription)")
    }
}

// MARK: - Paired Archive Watcher

/// Observes `DeviceLink/paired.json` via its parent directory (so atomic renames keep firing)
/// with a lightweight timer fallback when the directory doesn't exist yet.
private final class PairedDevicesWatcher: @unchecked Sendable {
    private static let fallbackBackoffSeconds: [Int] = [2, 5, 15, 30, 60]

    private let fileURL: URL
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "app.ohm.ohmd.paired-watch")
    private var dirSource: DispatchSourceFileSystemObject?
    private var fallbackTimer: DispatchSourceTimer?
    private var fallbackStep = 0
    private var lastStamp: PairedDeviceStore.Stamp?
    private var stopped = false

    init(fileURL: URL, onChange: @escaping @Sendable () -> Void) {
        (self.fileURL, self.onChange) = (fileURL, onChange)
        self.lastStamp = PairedDeviceStore.Stamp(of: fileURL)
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
            fallbackTimer?.cancel()
            fallbackTimer = nil
            dirSource?.cancel()
            dirSource = nil
        }
    }

    private func updateFallbackTimer() {
        guard dirSource == nil else {
            fallbackStep = 0
            fallbackTimer?.cancel()
            fallbackTimer = nil
            return
        }
        guard !stopped else { return }
        let maxIdx = Self.fallbackBackoffSeconds.count - 1
        let delay = Self.fallbackBackoffSeconds[min(fallbackStep, maxIdx)]
        fallbackStep = min(fallbackStep + 1, maxIdx)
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

    private func installDirSourceIfNeeded() {
        guard dirSource == nil else { return }
        let fd = open(fileURL.deletingLastPathComponent().path, O_EVTONLY)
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
        let current = PairedDeviceStore.Stamp(of: fileURL)
        guard current != lastStamp else { return }
        lastStamp = current
        onChange()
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
            let (hosting, port, ts) = (
                await server.isHosting, await server.listeningPort, await TailscaleRouteDetector.detectNodeInfo()
            )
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
                case "tabs": return ["ok": true, "tabs": OhmJSON.object(try await client.listShareableTabs())]
                case "open":
                    guard let url = params["url"] as? String else { return fail("Missing url") }
                    try await client.sendTab(urlString: url, title: nil)
                    return ["ok": true]
                case "send", "steer":
                    guard let prompt = params["prompt"] as? String else { return fail("Missing prompt") }
                    let rawSession = params["sessionID"] as? String
                    let sessionID = rawSession.flatMap(UUID.init(uuidString:))
                    if let rawSession, sessionID == nil { return fail("Invalid session ID '\(rawSession)'") }
                    let req = RemoteChatSendRequest(
                        sessionID: sessionID, prompt: prompt, steer: action == "steer",
                        workspacePath: params["cwd"] as? String)
                    return ["ok": true, "session": OhmJSON.object(try await client.sendChatMessage(req))]
                default:  // "stop"
                    guard let rawSession = params["sessionID"] as? String, let sessionID = UUID(uuidString: rawSession)
                    else { return fail("Missing or invalid sessionID") }
                    return ["ok": try await client.stopChatSession(sessionID)]
                }
            } catch {
                return fail(error.localizedDescription)
            }
        default: return fail("Unknown action '\(action)'")
        }
    }

    private func dialPeer(_ device: LinkedDevice) async throws -> DeviceLinkClient {
        let routes =
            device.routes.isEmpty
            ? [LinkRoute(kind: .bonjourLAN, endpoint: device.name, serviceName: device.name)] : device.routes
        let established = try await DeviceLinkRouteDialer.dial(
            routes: routes, localIdentity: identity, expectedPeerFingerprint: device.publicKeyFingerprint,
            transport: LANLinkTransport(identity: identity), attemptTimeout: Self.dialHandshakeTimeout)
        let session = LinkSession(channel: established.channel, grantedScope: device.grantedScope)
        await session.start()
        return DeviceLinkClient(session: session)
    }
}
