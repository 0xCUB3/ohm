import Darwin
import Foundation
import Synchronization

/// Resilient stdio <-> `AF_UNIX` MCP bridge shared by `OhmCLI` (`ohm mcp`) and `Ohm.app` (`--tool-bridge-stdio`).
///
/// It never dies because Ohm is closed: `initialize`, `ping`, and `resources/list` are answered locally from the
/// static catalog. `tools/list` comes from the socket whenever Ohm is reachable without launching it, so the listed
/// tools are exactly the ones that socket accepts (Ohm's Ask socket adds `workspace_*`); with Ohm closed it falls back
/// to the external catalog. The first `tools/call` or `resources/read` connects (launching Ohm in the background for
/// the default socket), authenticates with the persistent key file, and reconnects if Ohm restarts.
public enum OhmMCPStdioBridge {
    public struct Options: Sendable {
        public var socketPath: String
        /// A socket from `--socket` / `OHM_MCP_SOCKET` names one running Ohm, so the bridge never launches the app.
        public var socketIsExplicit: Bool
        public var nonce: String?
        /// Read at connect time when no `nonce` is given (`mcp.key`), so the secret never sits in argv or config.
        public var keyFileURL: URL?
        /// Starts Ohm when the socket isn't listening; nil never launches. Returns false when Ohm can't be found.
        public var launchApp: (@Sendable () -> Bool)?
        public var launchTimeoutSeconds: TimeInterval
        /// How long `ohm_auth` may wait, including an "Allow this app?" prompt in Ohm.
        public var authTimeoutSeconds: Int

        public init(
            socketPath: String = OhmUnixMCPServer.defaultSocketURL.path,
            socketIsExplicit: Bool? = nil,
            nonce: String? = nil,
            keyFileURL: URL? = nil,
            launchApp: (@Sendable () -> Bool)? = nil,
            launchTimeoutSeconds: TimeInterval = 8,
            authTimeoutSeconds: Int = 120
        ) {
            self.socketPath = socketPath
            self.socketIsExplicit = socketIsExplicit ?? (socketPath != OhmUnixMCPServer.defaultSocketURL.path)
            self.nonce = nonce.flatMap { $0.isEmpty ? nil : $0 }
            self.keyFileURL = keyFileURL
            self.launchApp = launchApp
            self.launchTimeoutSeconds = launchTimeoutSeconds
            self.authTimeoutSeconds = authTimeoutSeconds
        }

        /// Default socket: persistent key + background launch. Explicit socket: its nonce only, never launches.
        public init(client: OhmLiveClient) {
            self.init(
                socketPath: client.socketPath,
                socketIsExplicit: client.socketIsExplicit,
                nonce: client.nonce,
                keyFileURL: client.keyFileURL,
                launchApp: client.socketIsExplicit ? nil : OhmMCPStdioBridge.backgroundLauncher
            )
        }
    }

    @discardableResult
    public static func run(arguments: [String]) -> Int32 {
        run(options: Options(client: OhmLiveClient(target: OhmCLIArgParser.extractLiveTarget(arguments).target)))
    }

    @discardableResult
    public static func run(
        socketPath: String = OhmUnixMCPServer.defaultSocketURL.path,
        nonce: String? = ProcessInfo.processInfo.environment["OHM_MCP_NONCE"],
        inputFD: Int32 = STDIN_FILENO,
        outputFD: Int32 = STDOUT_FILENO
    ) -> Int32 {
        let isDefault = socketPath == OhmUnixMCPServer.defaultSocketURL.path
        let options = Options(
            socketPath: socketPath,
            nonce: nonce,
            keyFileURL: isDefault && (nonce ?? "").isEmpty ? OhmUnixMCPServer.defaultKeyURL : nil,
            launchApp: isDefault ? backgroundLauncher : nil
        )
        return run(options: options, inputFD: inputFD, outputFD: outputFD)
    }

    /// Serves stdin until the MCP client closes it; returns 0 then. Ohm going away never ends the bridge.
    @discardableResult
    public static func run(options: Options, inputFD: Int32 = STDIN_FILENO, outputFD: Int32 = STDOUT_FILENO) -> Int32 {
        SubprocessLifecycle.disableSigpipe(fd: outputFD)
        let session = StdioSession(options: options, output: MCPFrameWriter(fd: outputFD))
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = Darwin.read(inputFD, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            do {
                while let frame = try MCPJSONRPCFraming.extractNextFrameChecked(from: &buffer) {
                    session.handle(frame)
                }
            } catch {
                buffer.removeAll(keepingCapacity: false)
                session.reply(OhmMCPProtocol.error(id: NSNull(), code: -32700, message: "Parse error"))
            }
        }
        session.finish()
        return 0
    }

    static let backgroundLauncher: @Sendable () -> Bool = { launchOhmInBackground() }

    /// `open -g -b app.ohm.mac`: starts Ohm without stealing focus.
    public static func launchOhmInBackground() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", "-b", OhmUnixMCPServer.appBundleIdentifier]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    public static func connectUnixSocket(path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for i in 0..<pathBytes.count {
                buf[i] = UInt8(bitPattern: pathBytes[i])
            }
        }
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard res == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    public static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    public static func readLineFromFD(_ fd: Int32) -> String? {
        var data = Data()
        var byte: UInt8 = 0
        while Darwin.read(fd, &byte, 1) == 1 {
            if byte == 0x0A { break }
            data.append(byte)
        }
        return String(data: data, encoding: .utf8)
    }

    /// The reply a request gets when Ohm can't answer it: a tool error the agent can read, not a hung call.
    static func unavailableReply(id: MCPRequestID, method: String, message: String) -> [String: Any] {
        if method == "tools/call" {
            return OhmMCPProtocol.result(id: id.foundationValue, OhmMCPProtocol.toolTextResult(message, isError: true))
        }
        return OhmMCPProtocol.error(id: id.foundationValue, code: -32000, message: message)
    }
}

/// One live socket to Ohm and the requests awaiting replies on it.
private final class BridgeConnection: Sendable {
    let fd: Int32
    /// Left once the reader thread has relayed its last reply; safe to wait on any number of times.
    let readerDone = DispatchGroup()
    private let state = Mutex<(dead: Bool, pending: [MCPRequestID: String])>((false, [:]))

    init(fd: Int32) {
        self.fd = fd
        readerDone.enter()
    }

    var isDead: Bool { state.withLock { $0.dead } }

    /// False once the connection died, so the caller reconnects instead of waiting forever.
    func addPending(_ id: MCPRequestID, method: String) -> Bool {
        state.withLock { s in
            guard !s.dead else { return false }
            s.pending[id] = method
            return true
        }
    }

    func removePending(_ id: MCPRequestID) {
        state.withLock { _ = $0.pending.removeValue(forKey: id) }
    }

    /// Marks the connection dead and hands back every request it still owed a reply.
    func die() -> [MCPRequestID: String] {
        state.withLock { s in
            s.dead = true
            defer { s.pending.removeAll() }
            return s.pending
        }
    }
}

/// Bridge state owned by the stdin thread; only `BridgeConnection` and the output writer cross to the reader.
private final class StdioSession {
    private let options: OhmMCPStdioBridge.Options
    private let output: MCPFrameWriter
    private var connection: BridgeConnection?
    private var useContentLength = false
    private var clientName: String?
    private var clientVersion: String?
    private var launchedBefore = false

    init(options: OhmMCPStdioBridge.Options, output: MCPFrameWriter) {
        self.options = options
        self.output = output
    }

    func reply(_ object: [String: Any]) {
        output.send(object, useContentLength: useContentLength)
    }

    func handle(_ frame: MCPJSONRPCFraming.Frame) {
        useContentLength = frame.isContentLength
        guard let message = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] else {
            reply(OhmMCPProtocol.error(id: NSNull(), code: -32700, message: "Parse error"))
            return
        }
        let params = message["params"] as? [String: Any]
        guard let method = message["method"] as? String else {
            // A reply to a server-initiated request: pass it through when connected.
            forwardIfLive(frame)
            return
        }
        guard let rawID = message["id"] else {
            if method == "notifications/cancelled", let live = liveConnection {
                live.removePending(MCPRequestID(raw: params?["requestId"]))
                _ = OhmMCPStdioBridge.writeAll(fd: live.fd, data: encode(frame))
            } else if method != "notifications/initialized" {
                forwardIfLive(frame)
            }
            return
        }
        let id = MCPRequestID(raw: rawID)
        switch method {
        case "initialize":
            if let info = params?["clientInfo"] as? [String: Any] {
                clientName = (info["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                clientVersion = info["version"] as? String
            }
            reply(OhmMCPProtocol.result(id: id.foundationValue, OhmMCPProtocol.initializeResult(params: params)))
        case "ping":
            reply(OhmMCPProtocol.result(id: id.foundationValue, [String: Any]()))
        case "tools/list":
            if case .success = ensureConnection(launching: false) {
                forward(frame, id: id, method: method)
            } else {
                reply(OhmMCPProtocol.result(id: id.foundationValue, OhmMCPProtocol.toolsListResult()))
            }
        case "resources/list":
            reply(OhmMCPProtocol.result(id: id.foundationValue, OhmMCPProtocol.resourcesListResult()))
        case "resources/templates/list":
            reply(OhmMCPProtocol.result(id: id.foundationValue, OhmMCPProtocol.resourceTemplatesListResult()))
        case "tools/call", "resources/read":
            forward(frame, id: id, method: method)
        default:
            if liveConnection != nil {
                forward(frame, id: id, method: method)
            } else {
                reply(OhmMCPProtocol.error(id: id.foundationValue, code: -32601, message: "Method not found: \(method)"))
            }
        }
    }

    /// Stdin closed: let Ohm finish in-flight replies, then hang up.
    func finish() {
        guard let connection else { return }
        if !connection.isDead {
            _ = Darwin.shutdown(connection.fd, SHUT_WR)
        }
        connection.readerDone.wait()
        Darwin.close(connection.fd)
        self.connection = nil
    }

    private var liveConnection: BridgeConnection? {
        guard let connection, !connection.isDead else { return nil }
        return connection
    }

    private func encode(_ frame: MCPJSONRPCFraming.Frame) -> Data {
        MCPJSONRPCFraming.encodeFrame(payload: frame.payload, useContentLength: frame.isContentLength)
    }

    private func forwardIfLive(_ frame: MCPJSONRPCFraming.Frame) {
        if let live = liveConnection {
            _ = OhmMCPStdioBridge.writeAll(fd: live.fd, data: encode(frame))
        }
    }

    /// Sends a request to Ohm, connecting first; one retry covers a connection that died since the last call.
    private func forward(_ frame: MCPJSONRPCFraming.Frame, id: MCPRequestID, method: String) {
        for _ in 0..<2 {
            let live: BridgeConnection
            switch ensureConnection() {
            case .failure(let failure):
                reply(OhmMCPStdioBridge.unavailableReply(id: id, method: method, message: failure.message))
                return
            case .success(let connection):
                live = connection
            }
            if live.addPending(id, method: method) {
                if OhmMCPStdioBridge.writeAll(fd: live.fd, data: encode(frame)) { return }
                live.removePending(id)
            }
            _ = Darwin.shutdown(live.fd, SHUT_RDWR)
            live.readerDone.wait()
        }
        reply(OhmMCPStdioBridge.unavailableReply(id: id, method: method, message: OhmLiveClientError.noResponse.description))
    }

    private struct ConnectFailure: Error {
        let message: String
    }

    /// The live, authenticated connection, connecting first; `launching` lets the default socket start Ohm.
    private func ensureConnection(launching: Bool = true) -> Result<BridgeConnection, ConnectFailure> {
        if let connection {
            if !connection.isDead { return .success(connection) }
            connection.readerDone.wait()
            Darwin.close(connection.fd)
            self.connection = nil
        }

        var fd = OhmMCPStdioBridge.connectUnixSocket(path: options.socketPath)
        if fd == nil, launching, let launch = options.launchApp {
            guard launch() else {
                return .failure(ConnectFailure(message: "Couldn't find the Ohm app. Install Ohm, then try again."))
            }
            // The first launch waits for Ohm to start; later attempts only re-check, so an agent isn't stalled per call.
            let deadline = Date().addingTimeInterval(launchedBefore ? 1.5 : options.launchTimeoutSeconds)
            launchedBefore = true
            while fd == nil, Date() < deadline {
                usleep(100_000)
                fd = OhmMCPStdioBridge.connectUnixSocket(path: options.socketPath)
            }
        }
        guard let fd else {
            let message = options.socketIsExplicit ? OhmLiveClientError.notRunning.description : OhmMCPProtocol.accessOffMessage
            return .failure(ConnectFailure(message: message))
        }
        SubprocessLifecycle.disableSigpipe(fd: fd)

        if let failure = authenticate(fd: fd) {
            Darwin.close(fd)
            return .failure(failure)
        }
        let connection = BridgeConnection(fd: fd)
        self.connection = connection
        startReader(connection)
        return .success(connection)
    }

    /// `ohm_auth` with the explicit nonce or the key file, plus who is driving; nil on success.
    private func authenticate(fd: Int32) -> ConnectFailure? {
        let nonce = options.nonce ?? options.keyFileURL.flatMap { OhmUnixMCPServer.readPersistentKey(at: $0) }
        guard let nonce else {
            // The key file appears when the user turns external access on; without it the socket won't accept us.
            return options.keyFileURL == nil ? nil : ConnectFailure(message: OhmMCPProtocol.accessOffMessage)
        }
        var params: [String: Any] = ["nonce": nonce, "clientPID": Int(getppid())]
        if let name = clientName ?? MCPClientIdentity.detectAncestorClientName() { params["clientName"] = name }
        if let clientVersion { params["clientVersion"] = clientVersion }
        guard let body = try? JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": "__ohm_auth__", "method": "ohm_auth", "params": params
        ]) else { return ConnectFailure(message: OhmLiveClientError.noResponse.description) }

        var timeout = timeval(tv_sec: options.authTimeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        defer {
            var none = timeval(tv_sec: 0, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
        }
        guard OhmMCPStdioBridge.writeAll(fd: fd, data: MCPJSONRPCFraming.encodeFrame(payload: body, useContentLength: false)),
              let line = OhmMCPStdioBridge.readLineFromFD(fd), !line.isEmpty,
              let response = OhmJSON.parseObject(line) else {
            return ConnectFailure(message: OhmLiveClientError.noResponse.description)
        }
        guard let error = response["error"] as? [String: Any] else { return nil }
        if error["code"] as? Int == -32001 {
            return ConnectFailure(message: options.nonce == nil
                ? "Ohm rejected this Mac's agent key. In Ohm Settings -> AI Apps -> Other Apps, turn 'Let other AI apps use Ohm' off and on, then try again."
                : OhmLiveClientError.rejectedSessionKey.description)
        }
        return ConnectFailure(message: (error["message"] as? String) ?? "Ohm refused the connection.")
    }

    /// Relays Ohm's replies to stdout; when Ohm hangs up, every request still waiting gets an error reply.
    private func startReader(_ connection: BridgeConnection) {
        let output = output
        let fallbackFraming = useContentLength
        Thread.detachNewThread {
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65_536)
            readLoop: while true {
                let n = Darwin.read(connection.fd, &chunk, chunk.count)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                while true {
                    let next: MCPJSONRPCFraming.Frame?
                    do {
                        next = try MCPJSONRPCFraming.extractNextFrameChecked(from: &buffer)
                    } catch {
                        break readLoop
                    }
                    guard let frame = next else { break }
                    if let object = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any],
                       let rawID = object["id"] {
                        connection.removePending(MCPRequestID(raw: rawID))
                    }
                    output.sendPayload(frame.payload, useContentLength: frame.isContentLength)
                }
            }
            let message = "Ohm closed the connection before answering (it quit or stopped agent access). Try again."
            for (id, method) in connection.die() {
                output.send(OhmMCPStdioBridge.unavailableReply(id: id, method: method, message: message), useContentLength: fallbackFraming)
            }
            connection.readerDone.leave()
        }
    }
}
