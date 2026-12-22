import Darwin
import Foundation
import Synchronization

public enum OhmSocketClientError: Error, Sendable, Equatable, CustomStringConvertible {
    case notRunning
    case needsSessionKey
    case rejectedSessionKey
    case noResponse
    case toolFailed(String)

    public var description: String {
        switch self {
        case .notRunning:
            "Ohm isn't running or Command Line access is off. Open Ohm Settings -> AI & Memory -> Command Line and turn on 'Use Ohm from the Command Line'."
        case .needsSessionKey:
            "Ohm requires its local session key (mcp.key or --nonce)."
        case .rejectedSessionKey:
            "Ohm rejected the session key. Toggle Command Line access in Ohm Settings to rotate it."
        case .noResponse:
            "Ohm stopped responding before answering."
        case .toolFailed(let message):
            message
        }
    }
}

/// Auto-discovering Unix-socket JSON-RPC client for the running Ohm app (`ohm tabs`, `open`, `snapshot`, `act`, `repl`, `screenshot`, `mcp`).
/// Automatically discovers the current user's `0700`-protected socket and `0600` key file with zero manual `--socket`/`--nonce` friction.
public struct OhmSocketClient: Sendable {
    public var socketPath: String
    public var nonce: String?
    public var timeoutSeconds: Int
    public var socketIsExplicit: Bool
    public var keyFileURL: URL?
    public var chatID: UUID?

    public init(
        target: OhmLiveTarget = OhmLiveTarget(),
        timeoutSeconds: Int = 150,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let explicitSocket = target.socketPath ?? environment["OHM_MCP_SOCKET"].flatMap { $0.isEmpty ? nil : $0 }
        let resolvedSocket = explicitSocket ?? Self.discoverLocalSocketURL().path
        self.socketPath = resolvedSocket
        self.socketIsExplicit = explicitSocket != nil
        self.nonce = target.nonce ?? environment["OHM_MCP_NONCE"]
        self.timeoutSeconds = timeoutSeconds
        self.chatID = target.chatID
        if (self.nonce ?? "").isEmpty {
            let candidateKey = URL(fileURLWithPath: resolvedSocket)
                .deletingLastPathComponent()
                .appendingPathComponent("mcp.key", isDirectory: false)
            self.keyFileURL = candidateKey
        } else {
            self.keyFileURL = nil
        }
    }

    /// Returns the current user's default Ohm Unix socket path.
    public static func discoverLocalSocketURL() -> URL {
        OhmUnixMCPServer.defaultSocketURL
    }

    /// Verifies that `url` is a Unix domain socket owned by the current effective user inside a `0700` user-owned directory.
    public static func isOwnedLiveSocket(at url: URL) -> Bool {
        var dirStat = stat()
        let dirPath = url.deletingLastPathComponent().path
        guard lstat(dirPath, &dirStat) == 0,
            (dirStat.st_mode & S_IFMT) == S_IFDIR,
            dirStat.st_uid == geteuid(),
            (dirStat.st_mode & 0o077) == 0
        else {
            return false
        }
        var sockStat = stat()
        guard lstat(url.path, &sockStat) == 0,
            (sockStat.st_mode & S_IFMT) == S_IFSOCK,
            sockStat.st_uid == geteuid()
        else {
            return false
        }
        return true
    }

    public var isTargeted: Bool {
        socketIsExplicit || !(nonce ?? "").isEmpty || Self.isOwnedLiveSocket(at: URL(fileURLWithPath: socketPath))
    }

    public func resolvedNonce() -> String? {
        if let nonce, !nonce.isEmpty { return nonce }
        return keyFileURL.flatMap { OhmUnixMCPServer.readPersistentKey(at: $0) }
    }

    public func ping() throws {
        _ = try call(method: "ping", params: [:])
    }

    /// The socket an agent may reach the person's tabs through in chat `chatID`, once Ohm knows which pages they took
    /// out of it: nil when it doesn't answer and there are any, so the agent works without tabs rather than against them.
    public func socket(forChat chatID: UUID, takenOutPages pages: [String]) -> String? {
        let knows =
            (try? call(method: OhmMCPProtocol.chatPagesMethod, params: ["chatID": chatID.uuidString, "pages": pages]))
        return knows != nil || pages.isEmpty ? socketPath : nil
    }

    public func callTool(_ name: String, arguments: [String: Any] = [:]) throws -> String {
        let result = try call(method: "tools/call", params: ["name": name, "arguments": arguments])
        let content = (result["content"] as? [[String: Any]]) ?? []
        let text = content.first { $0["type"] as? String == "text" }?["text"] as? String ?? ""
        if result["isError"] as? Bool == true {
            throw OhmSocketClientError.toolFailed(Self.toolErrorMessage(text))
        }
        if name == "browser_screenshot",
            let imageBlock = content.first(where: { $0["type"] as? String == "image" }),
            let data = imageBlock["data"] as? String,
            var meta = OhmJSON.parseObject(text)
        {
            let mime = (imageBlock["mimeType"] as? String) ?? "image/jpeg"
            meta[mime == "image/png" ? "base64PNG" : "base64JPEG"] = data
            return OhmJSON.string(meta)
        }
        return text
    }

    public static func toolErrorMessage(_ contentJSON: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(contentJSON.utf8)) as? [String: Any],
            object.count == 1, let message = object["error"] as? String
        else { return contentJSON }
        return plainMessage(message)
    }

    public static func plainMessage(_ raw: String) -> String {
        func payload(_ text: String) -> String? {
            guard let open = text.firstIndex(of: "("), text.hasSuffix(")"),
                text[..<open].allSatisfy({ $0.isLetter || $0.isNumber })
            else { return nil }
            return String(text[text.index(after: open)..<text.index(before: text.endIndex)])
        }
        var text = raw
        while let inner = payload(text) {
            if let message = try? JSONDecoder().decode(String.self, from: Data(inner.utf8)) { return message }
            guard payload(inner) != nil else { break }
            text = inner
        }
        return text
    }

    private func call(method: String, params: [String: Any]) throws -> [String: Any] {
        guard let fd = OhmMCPStdioBridge.connectUnixSocket(path: socketPath) else {
            throw OhmSocketClientError.notRunning
        }
        defer { close(fd) }
        SubprocessLifecycle.disableSigpipe(fd: fd)
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        if let nonce = resolvedNonce() {
            var params: [String: Any] = [
                "nonce": nonce, "clientName": MCPClientIdentity.commandName, "clientPID": Int(getpid()),
            ]
            if let chatID { params["chatID"] = chatID.uuidString }
            let auth = try send(fd: fd, ["jsonrpc": "2.0", "id": 0, "method": "ohm_auth", "params": params])
            if let error = auth["error"] as? [String: Any] {
                if error["code"] as? Int == -32001 { throw OhmSocketClientError.rejectedSessionKey }
                throw OhmSocketClientError.toolFailed((error["message"] as? String) ?? "Ohm refused the connection.")
            }
        }
        let response = try send(fd: fd, ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        if let error = response["error"] as? [String: Any] {
            if error["code"] as? Int == -32001 { throw OhmSocketClientError.needsSessionKey }
            throw OhmSocketClientError.toolFailed((error["message"] as? String) ?? "Ohm returned an error.")
        }
        return (response["result"] as? [String: Any]) ?? [:]
    }

    private func send(fd: Int32, _ payload: [String: Any]) throws -> [String: Any] {
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)
        guard OhmMCPStdioBridge.writeAll(fd: fd, data: data),
            let line = OhmMCPStdioBridge.readLineFromFD(fd), !line.isEmpty,
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        else {
            throw OhmSocketClientError.noResponse
        }
        return object
    }
}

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
        /// The chat this bridge works for, which every connection names.
        public var chatID: UUID?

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
        public init(client: OhmSocketClient) {
            self.init(
                socketPath: client.socketPath,
                socketIsExplicit: client.socketIsExplicit,
                nonce: client.nonce,
                keyFileURL: client.keyFileURL,
                launchApp: client.socketIsExplicit ? nil : OhmMCPStdioBridge.backgroundLauncher
            )
            chatID = client.chatID
        }
    }

    @discardableResult
    public static func run(arguments: [String]) -> Int32 {
        run(options: Options(client: OhmSocketClient(target: OhmCLIArgParser.extractLiveTarget(arguments).target)))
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
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard getpeereid(fd, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
            Darwin.close(fd)
            return nil
        }
        SubprocessLifecycle.configureBoundedSocket(fd: fd, sendTimeoutSeconds: 10)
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
    private let writeLock = Mutex<Void>(())
    private let socketState = Mutex(SocketState())
    private let state = Mutex<(dead: Bool, pending: [MCPRequestID: String])>((false, [:]))

    private struct SocketState: Sendable {
        var closed = false
        var readShutdown = false
        var writeShutdown = false
        var activeOps = 0
    }

    init(fd: Int32) {
        self.fd = fd
        readerDone.enter()
    }

    var isDead: Bool {
        state.withLock { $0.dead }
            || socketState.withLock { $0.closed || ($0.readShutdown && $0.writeShutdown) }
    }

    private func beginWrite() -> Int32? {
        socketState.withLock { s in
            guard !s.closed, !s.writeShutdown else { return nil }
            s.activeOps += 1
            return fd
        }
    }

    private func endOp() {
        let shouldClose = socketState.withLock { s -> Bool in
            s.activeOps -= 1
            return s.closed && s.activeOps == 0
        }
        if shouldClose {
            _ = Darwin.close(fd)
        }
    }

    func writeFrame(_ data: Data, beforeShutdownOnFailure: (() -> Void)? = nil) -> Bool {
        writeLock.withLock { _ in
            guard let targetFD = beginWrite() else { return false }
            defer { endOp() }
            if OhmMCPStdioBridge.writeAll(fd: targetFD, data: data) {
                return true
            }
            beforeShutdownOnFailure?()
            shutdownSocket()
            return false
        }
    }

    func shutdownWrite() {
        let targetFD = socketState.withLock { s -> Int32? in
            guard !s.closed, !s.writeShutdown else { return nil }
            s.writeShutdown = true
            s.activeOps += 1
            return fd
        }
        guard let targetFD else { return }
        defer { endOp() }
        _ = Darwin.shutdown(targetFD, SHUT_WR)
    }

    func shutdownSocket() {
        let targetFD = socketState.withLock { s -> Int32? in
            guard !s.closed, !(s.readShutdown && s.writeShutdown) else { return nil }
            s.readShutdown = true
            s.writeShutdown = true
            s.activeOps += 1
            return fd
        }
        guard let targetFD else { return }
        defer { endOp() }
        _ = Darwin.shutdown(targetFD, SHUT_RDWR)
    }

    func closeSocket() {
        let action = socketState.withLock { s -> (shouldShutdown: Bool, shouldClose: Bool)? in
            guard !s.closed else { return nil }
            s.closed = true
            let shouldShutdown = !(s.readShutdown && s.writeShutdown)
            s.readShutdown = true
            s.writeShutdown = true
            if shouldShutdown {
                s.activeOps += 1
                return (true, false)
            }
            return (false, s.activeOps == 0)
        }
        guard let action else { return }
        if action.shouldShutdown {
            defer { endOp() }
            _ = Darwin.shutdown(fd, SHUT_RDWR)
        } else if action.shouldClose {
            _ = Darwin.close(fd)
        }
    }

    /// False once the connection died, so the caller reconnects instead of waiting forever.
    func addPending(_ id: MCPRequestID, method: String) -> Bool {
        state.withLock { s in
            guard !s.dead else { return false }
            s.pending[id] = method
            return true
        }
    }

    @discardableResult
    func removePending(_ id: MCPRequestID) -> Bool {
        state.withLock { $0.pending.removeValue(forKey: id) != nil }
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
                if !live.writeFrame(encode(frame)) {
                    retire(live)
                }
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
                reply(
                    OhmMCPProtocol.error(id: id.foundationValue, code: -32601, message: "Method not found: \(method)"))
            }
        }
    }

    /// Stdin closed: let Ohm finish in-flight replies, then hang up.
    func finish() {
        guard let connection else { return }
        if !connection.isDead {
            connection.shutdownWrite()
        }
        connection.readerDone.wait()
        connection.closeSocket()
        self.connection = nil
    }

    private func retire(_ connection: BridgeConnection) {
        connection.shutdownSocket()
        connection.readerDone.wait()
        connection.closeSocket()
        if self.connection === connection {
            self.connection = nil
        }
    }

    private var liveConnection: BridgeConnection? {
        guard let connection, !connection.isDead else { return nil }
        return connection
    }

    private func encode(_ frame: MCPJSONRPCFraming.Frame) -> Data {
        MCPJSONRPCFraming.encodeFrame(payload: frame.payload, useContentLength: frame.isContentLength)
    }

    private func forwardIfLive(_ frame: MCPJSONRPCFraming.Frame) {
        if let live = liveConnection, !live.writeFrame(encode(frame)) {
            retire(live)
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
                var removedPendingBeforeShutdown = false
                if live.writeFrame(
                    encode(frame),
                    beforeShutdownOnFailure: {
                        removedPendingBeforeShutdown = live.removePending(id)
                    }
                ) {
                    return
                }
                let ownsRetry = removedPendingBeforeShutdown || live.removePending(id)
                retire(live)
                if !ownsRetry {
                    // The reader already drained and answered this request before we could retry it.
                    return
                }
                continue
            }
            retire(live)
        }
        reply(
            OhmMCPStdioBridge.unavailableReply(
                id: id, method: method, message: OhmSocketClientError.noResponse.description))
    }

    private struct ConnectFailure: Error {
        let message: String
    }

    /// The live, authenticated connection, connecting first; `launching` lets the default socket start Ohm.
    private func ensureConnection(launching: Bool = true) -> Result<BridgeConnection, ConnectFailure> {
        if let connection {
            if !connection.isDead { return .success(connection) }
            retire(connection)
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
            let message =
                options.socketIsExplicit ? OhmSocketClientError.notRunning.description : OhmMCPProtocol.accessOffMessage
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
        if let chatID = options.chatID { params["chatID"] = chatID.uuidString }
        guard
            let body = try? JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": "__ohm_auth__", "method": "ohm_auth", "params": params,
            ])
        else { return ConnectFailure(message: OhmSocketClientError.noResponse.description) }

        var timeout = timeval(tv_sec: options.authTimeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        defer {
            var none = timeval(tv_sec: 0, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
        }
        guard
            OhmMCPStdioBridge.writeAll(
                fd: fd, data: MCPJSONRPCFraming.encodeFrame(payload: body, useContentLength: false)),
            let line = OhmMCPStdioBridge.readLineFromFD(fd), !line.isEmpty,
            let response = OhmJSON.parseObject(line)
        else {
            return ConnectFailure(message: OhmSocketClientError.noResponse.description)
        }
        guard let error = response["error"] as? [String: Any] else { return nil }
        if error["code"] as? Int == -32001 {
            return ConnectFailure(
                message: options.nonce == nil
                    ? "Ohm rejected this Mac's agent key. In Ohm Settings -> AI & Memory -> Command Line, toggle 'Use Ohm from the Command Line' off and on, then try again."
                    : OhmSocketClientError.rejectedSessionKey.description)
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
                        let rawID = object["id"]
                    {
                        connection.removePending(MCPRequestID(raw: rawID))
                    }
                    output.sendPayload(frame.payload, useContentLength: frame.isContentLength)
                }
            }
            let message = "Ohm closed the connection before answering (it quit or stopped agent access). Try again."
            for (id, method) in connection.die() {
                output.send(
                    OhmMCPStdioBridge.unavailableReply(id: id, method: method, message: message),
                    useContentLength: fallbackFraming)
            }
            connection.readerDone.leave()
        }
    }
}
