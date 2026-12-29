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
            "Ohm isn't running or Command Line access is off. "
                + "Open Ohm Settings → Advanced → Command Line and turn on 'Use Ohm from the Command Line'."
        case .needsSessionKey: "Ohm requires its local session key (mcp.key or --nonce)."
        case .rejectedSessionKey:
            "Ohm rejected the session key. Toggle Command Line access in Ohm Settings to rotate it."
        case .noResponse: "Ohm stopped responding before answering."
        case .toolFailed(let message): message
        }
    }
}

/// Auto-discovering Unix-socket JSON-RPC client for the running Ohm app.
public struct OhmSocketClient: Sendable {
    public var socketPath: String
    public var nonce: String?
    public var timeoutSeconds: Int
    public var socketIsExplicit: Bool
    public var keyFileURL: URL?
    public var chatID: UUID?
    public var spaceID: UUID?

    public init(
        target: OhmLiveTarget = OhmLiveTarget(), timeoutSeconds: Int = 3_700,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let explicit = target.socketPath ?? environment["OHM_MCP_SOCKET"].flatMap { $0.isEmpty ? nil : $0 }
        let resolved = explicit ?? Self.discoverLocalSocketURL().path
        (socketPath, socketIsExplicit) = (resolved, explicit != nil)
        // Only inherit `OHM_MCP_NONCE` when paired with an explicit socket; default `mcp.sock` uses `mcp.key`.
        let envNonce = explicit != nil ? environment["OHM_MCP_NONCE"] : nil
        (nonce, self.timeoutSeconds, chatID, spaceID) = (
            target.nonce ?? envNonce, timeoutSeconds, target.chatID, target.spaceID
        )
        keyFileURL =
            (nonce ?? "").isEmpty
            ? URL(fileURLWithPath: resolved).deletingLastPathComponent().appendingPathComponent("mcp.key") : nil
    }

    public static func discoverLocalSocketURL() -> URL { OhmUnixMCPServer.defaultSocketURL }

    /// Verifies `url` is a user-owned Unix socket inside a `0700` user-owned directory.
    public static func isOwnedLiveSocket(at url: URL) -> Bool {
        func isOwned(_ path: String, type: mode_t, groupOtherMask: mode_t = 0) -> Bool {
            var info = stat()
            return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == type && info.st_uid == geteuid()
                && (info.st_mode & groupOtherMask) == 0
        }
        return isOwned(url.deletingLastPathComponent().path, type: S_IFDIR, groupOtherMask: 0o077)
            && isOwned(url.path, type: S_IFSOCK)
    }

    public var isTargeted: Bool {
        socketIsExplicit || !(nonce ?? "").isEmpty || Self.isOwnedLiveSocket(at: URL(fileURLWithPath: socketPath))
    }

    public func resolvedNonce() -> String? {
        if let nonce, !nonce.isEmpty { return nonce }
        return keyFileURL.flatMap { OhmUnixMCPServer.readPersistentKey(at: $0) }
    }

    public func ping() throws { _ = try call(method: "ping", params: [:]) }
    public func statusInfo() throws -> [String: Any] { try call(method: "ping", params: [:]) }

    /// Returns the socket path for `chatID` once Ohm acknowledges removed pages; nil if unreachable and pages remain.
    public func socket(forChat chatID: UUID, takenOutPages pages: [String]) -> String? {
        let params: [String: Any] = ["chatID": chatID.uuidString, "pages": pages]
        return (try? call(method: OhmMCPProtocol.chatPagesMethod, params: params)) != nil || pages.isEmpty
            ? socketPath : nil
    }

    public func callTool(_ name: String, arguments: [String: Any] = [:]) throws -> String {
        let result = try call(
            method: "tools/call", params: ["name": name, "arguments": arguments, "structured": true])
        let content = (result["content"] as? [[String: Any]]) ?? []
        let text = content.first { $0["type"] as? String == "text" }?["text"] as? String ?? ""
        if result["isError"] as? Bool == true { throw OhmSocketClientError.toolFailed(Self.toolErrorMessage(text)) }
        let effectiveName =
            (name == AgentToolCatalog.toolCallToolName ? (arguments["name"] as? String) : nil) ?? name
        if effectiveName == "browser_screenshot",
            let image = content.first(where: { $0["type"] as? String == "image" }),
            let data = image["data"] as? String, var meta = OhmJSON.parseObject(text)
        {
            meta[(image["mimeType"] as? String) == "image/png" ? "base64PNG" : "base64JPEG"] = data
            return OhmJSON.string(meta)
        }
        if effectiveName == "browser_tabs",
            !text.hasPrefix("["),
            let restored = Self.restoreTabsJSON(from: text)
        {
            return restored
        }
        if effectiveName == "browser_snapshot" || effectiveName == "browser_read",
            OhmJSON.parseObject(text) == nil,
            let restored = Self.restoreFramedJSON(from: text, toolName: effectiveName)
        {
            return restored
        }
        return text
    }

    /// Reconstructs JSON tab summaries from `OhmMCPProtocol`'s Space-grouped compact rows for CLI callers.
    public static func restoreTabsJSON(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("[") else { return nil }
        var spaceName: String?
        var spaceID: String?
        var deviceName: String?
        var tabs: [[String: Any]] = []
        for rawLine in trimmed.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            if line.hasPrefix("# Space: ") {
                deviceName = nil
                let rest = String(line.dropFirst("# Space: ".count))
                if let open = rest.lastIndex(of: "("), rest.hasSuffix(")") {
                    let candidateID = String(rest[rest.index(after: open)..<rest.index(before: rest.endIndex)])
                    let candidateName = String(rest[..<open]).trimmingCharacters(in: .whitespaces)
                    spaceID = candidateID.isEmpty ? nil : candidateID
                    spaceName = candidateName.isEmpty ? nil : candidateName
                } else {
                    spaceID = nil
                    spaceName = rest.isEmpty ? nil : rest
                }
                continue
            }
            if line.hasPrefix("# Device: ") {
                spaceID = nil
                spaceName = nil
                let name = String(line.dropFirst("# Device: ".count)).trimmingCharacters(in: .whitespaces)
                deviceName = name.isEmpty ? nil : name
                continue
            }
            if line == "# Tabs" {
                spaceID = nil
                spaceName = nil
                deviceName = nil
                continue
            }
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            let head = parts[0].split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard let first = head.first, !first.isEmpty else { continue }
            let id = String(first)
            let marks = head.count > 1 ? String(head[1]) : ""
            let title = String(parts[1])
            let rawURL = String(parts[2])
            let urlString: String
            if rawURL.isEmpty || rawURL.contains("://") || rawURL.hasPrefix("about:") || rawURL.hasPrefix("ohm:")
                || rawURL.hasPrefix("file:")
            {
                urlString = rawURL
            } else {
                urlString = "https://\(rawURL)"
            }
            var entry: [String: Any] = [
                "id": id,
                "title": title,
                "urlString": urlString,
                "isActive": marks.contains("*"),
                "isPrivate": false,
                "engine": marks.contains("C") ? "compatibility" : "webkit",
            ]
            if marks.contains("P") { entry["isPinned"] = true }
            if marks.contains("M") { entry["isMuted"] = true }
            if marks.contains("S") { entry["isPlayingAudio"] = true }
            if marks.contains("L") { entry["splitSide"] = "leading" }
            if marks.contains("R") { entry["splitSide"] = "trailing" }
            if let deviceName {
                entry["device"] = deviceName
                entry["isAttached"] = true
                entry["isLive"] = !marks.contains("!")
                if marks.contains("@") { entry["isUsedByDefault"] = true }
            } else {
                if marks.contains("@") { entry["isAgentTab"] = true }
                if let spaceID { entry["spaceID"] = spaceID }
                if let spaceName { entry["spaceName"] = spaceName }
            }
            tabs.append(entry)
        }
        guard !tabs.isEmpty else { return nil }
        return OhmJSON.string(tabs)
    }

    private static func restoreFramedJSON(from text: String, toolName: String) -> String? {
        let headerLine: String
        let body: String
        if let newline = text.firstIndex(of: "\n") {
            headerLine = String(text[..<newline])
            body = String(text[text.index(after: newline)...])
        } else {
            headerLine = text
            body = ""
        }
        guard var header = OhmJSON.parseObject(headerLine) else { return nil }
        if toolName == "browser_snapshot" {
            header["tree"] = body
        } else {
            header["paragraphs"] = body.isEmpty ? [] : body.components(separatedBy: "\n\n")
        }
        return OhmJSON.string(header)
    }

    public static func toolErrorMessage(_ contentJSON: String) -> String {
        guard let object = OhmJSON.parseObject(contentJSON), object.count == 1, let message = object["error"] as? String
        else { return contentJSON }
        return plainMessage(message)
    }

    private static let plainMessageDecoder = JSONDecoder()

    public static func plainMessage(_ raw: String) -> String {
        func payload(_ text: Substring) -> Substring? {
            guard let open = text.firstIndex(of: "("), text.hasSuffix(")"),
                text[..<open].allSatisfy({ $0.isLetter || $0.isNumber })
            else { return nil }
            return text[text.index(after: open)..<text.index(before: text.endIndex)]
        }
        var text = raw[...]
        while let inner = payload(text) {
            if let message = try? plainMessageDecoder.decode(String.self, from: Data(inner.utf8)) { return message }
            guard payload(inner) != nil else { break }
            text = inner
        }
        return String(text)
    }

    private func call(method: String, params: [String: Any]) throws -> [String: Any] {
        guard let fd = OhmMCPStdioBridge.connectUnixSocket(path: socketPath) else {
            throw OhmSocketClientError.notRunning
        }
        defer { close(fd) }
        OhmMCPStdioBridge.setReceiveTimeout(fd: fd, seconds: timeoutSeconds)
        if let nonce = resolvedNonce() {
            try OhmMCPStdioBridge.authenticate(
                fd: fd, id: 0, nonce: nonce, clientName: MCPClientIdentity.commandName, clientVersion: nil,
                clientPID: Int(getpid()), chatID: chatID, spaceID: spaceID, rejectedError: .rejectedSessionKey)
        }
        // Tool calls may wait on the person; closing Ohm drops the socket.
        if method == "tools/call" { OhmMCPStdioBridge.setReceiveTimeout(fd: fd, seconds: 0) }
        let body = try JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let frame = MCPJSONRPCFraming.encodeFrame(payload: body, useContentLength: false)
        guard OhmMCPStdioBridge.writeAll(fd: fd, data: frame), let line = OhmMCPStdioBridge.readLineFromFD(fd),
            !line.isEmpty, let response = OhmJSON.parseObject(line)
        else { throw OhmSocketClientError.noResponse }
        if let error = response["error"] as? [String: Any] {
            if error["code"] as? Int == -32001 { throw OhmSocketClientError.needsSessionKey }
            throw OhmSocketClientError.toolFailed((error["message"] as? String) ?? "Ohm returned an error.")
        }
        return (response["result"] as? [String: Any]) ?? [:]
    }
}

/// Resilient stdio <-> `AF_UNIX` MCP bridge shared by `OhmCLI` (`ohm mcp`) and `Ohm.app` (`--tool-bridge-stdio`).
public enum OhmMCPStdioBridge {
    public struct Options: Sendable {
        public var socketPath: String
        public var socketIsExplicit: Bool
        public var nonce: String?
        public var keyFileURL: URL?
        public var launchApp: (@Sendable () -> Bool)?
        public var launchTimeoutSeconds: TimeInterval
        public var authTimeoutSeconds: Int
        public var chatID: UUID?
        public var spaceID: UUID?

        public init(
            socketPath: String = OhmUnixMCPServer.defaultSocketURL.path, socketIsExplicit: Bool? = nil,
            nonce: String? = nil, keyFileURL: URL? = nil, launchApp: (@Sendable () -> Bool)? = nil,
            launchTimeoutSeconds: TimeInterval = 8, authTimeoutSeconds: Int = 120
        ) {
            let isExplicit = socketIsExplicit ?? (socketPath != OhmUnixMCPServer.defaultSocketURL.path)
            (self.socketPath, self.keyFileURL, self.launchApp) = (socketPath, keyFileURL, launchApp)
            self.socketIsExplicit = isExplicit
            self.nonce = nonce.flatMap { $0.isEmpty ? nil : $0 }
            (self.launchTimeoutSeconds, self.authTimeoutSeconds) = (launchTimeoutSeconds, authTimeoutSeconds)
        }

        /// Default socket: persistent key and background launch.
        /// Explicit socket: its nonce only and never launches.
        public init(client: OhmSocketClient) {
            self.init(
                socketPath: client.socketPath, socketIsExplicit: client.socketIsExplicit, nonce: client.nonce,
                keyFileURL: client.keyFileURL,
                launchApp: client.socketIsExplicit ? nil : OhmMCPStdioBridge.backgroundLauncher)
            chatID = client.chatID
            spaceID = client.spaceID
        }
    }

    /// Serves stdin until the MCP client closes it; returns 0 then. Ohm going away never ends the bridge.
    @discardableResult
    public static func run(options: Options, inputFD: Int32 = STDIN_FILENO, outputFD: Int32 = STDOUT_FILENO) -> Int32 {
        SubprocessLifecycle.disableSigpipe(fd: outputFD)
        let session = StdioSession(options: options, output: MCPFrameWriter(fd: outputFD))
        readFrames(from: inputFD, chunkSize: 8_192, onFrame: session.handle) { buffer in
            buffer.removeAll(keepingCapacity: false)
            session.reply(OhmMCPProtocol.error(id: NSNull(), code: -32700, message: "Parse error"))
            return true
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
        } catch { return false }
    }

    public static func connectUnixSocket(path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard UnixSocket.connect(fd, to: path) else {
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

    public static func writeAll(fd: Int32, data: Data) -> Bool { PrivateFile.writeAll(data, to: fd) }

    public static func readLineFromFD(_ fd: Int32, maxBytes: Int = 4 * 1024 * 1024) -> String? {
        var data = Data()
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4_096) { chunk in
            while data.count < maxBytes {
                let peeked = Darwin.recv(fd, chunk.baseAddress, chunk.count, MSG_PEEK)
                if peeked < 0 {
                    if errno == EINTR { continue }
                    if errno == ENOTSOCK {
                        var byte: UInt8 = 0
                        while data.count < maxBytes, Darwin.read(fd, &byte, 1) == 1 {
                            if byte == 0x0A { return String(data: data, encoding: .utf8) }
                            data.append(byte)
                        }
                        return data.count >= maxBytes ? nil : String(data: data, encoding: .utf8)
                    }
                    return nil
                }
                if peeked == 0 { break }
                let newline = chunk[..<peeked].firstIndex(of: 0x0A)
                let take = newline.map { $0 + 1 } ?? peeked
                if data.count + (newline ?? peeked) > maxBytes { return nil }
                var drained = 0
                while drained < take {
                    let n = Darwin.recv(fd, chunk.baseAddress!.advanced(by: drained), take - drained, 0)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { return nil }
                    drained += n
                }
                if let newline {
                    data.append(contentsOf: chunk[..<newline])
                    return String(data: data, encoding: .utf8)
                }
                data.append(contentsOf: chunk[..<take])
            }
            return data.count >= maxBytes ? nil : String(data: data, encoding: .utf8)
        }
    }

    fileprivate static func setReceiveTimeout(fd: Int32, seconds: Int) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    fileprivate static func readFrames(
        from fd: Int32, chunkSize: Int, onFrame: (MCPJSONRPCFraming.Frame) -> Void,
        onParseError: (inout Data) -> Bool
    ) {
        var buffer = Data()
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: chunkSize) { chunk in
            while true {
                let n = Darwin.read(fd, chunk.baseAddress, chunk.count)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                do {
                    while let frame = try MCPJSONRPCFraming.extractNextFrameChecked(from: &buffer) { onFrame(frame) }
                } catch {
                    if !onParseError(&buffer) { break }
                }
            }
        }
    }

    fileprivate static func authenticate(
        fd: Int32, id: Any, nonce: String, clientName: String?, clientVersion: String?, clientPID: Int,
        chatID: UUID?, spaceID: UUID?, rejectedError: OhmSocketClientError
    ) throws {
        var params: [String: Any] = ["nonce": nonce, "clientPID": clientPID]
        if let clientName { params["clientName"] = clientName }
        if let clientVersion { params["clientVersion"] = clientVersion }
        if let chatID { params["chatID"] = chatID.uuidString }
        if let spaceID { params["spaceID"] = spaceID.uuidString }
        guard
            let body = try? JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": id, "method": "ohm_auth", "params": params,
            ]),
            writeAll(fd: fd, data: MCPJSONRPCFraming.encodeFrame(payload: body, useContentLength: false)),
            let line = readLineFromFD(fd), !line.isEmpty, let response = OhmJSON.parseObject(line)
        else { throw OhmSocketClientError.noResponse }
        guard let error = response["error"] as? [String: Any] else { return }
        if error["code"] as? Int == -32001 { throw rejectedError }
        throw OhmSocketClientError.toolFailed((error["message"] as? String) ?? "Ohm refused the connection.")
    }

    static func unavailableReply(id: MCPRequestID, method: String, message: String) -> [String: Any] {
        method == "tools/call"
            ? OhmMCPProtocol.result(id: id.foundationValue, OhmMCPProtocol.toolTextResult(message, isError: true))
            : OhmMCPProtocol.error(id: id.foundationValue, code: -32000, message: message)
    }
}

/// One live socket to Ohm and the requests awaiting replies on it.
private final class BridgeConnection: Sendable {
    let socket: SharedSocket
    let readerDone = DispatchGroup()
    private let state = Mutex<(dead: Bool, pending: [MCPRequestID: String])>((false, [:]))

    init(fd: Int32) {
        socket = SharedSocket(fd: fd)
        readerDone.enter()
    }

    var isDead: Bool { state.withLock { $0.dead } || socket.isDown }

    func addPending(_ id: MCPRequestID, method: String) -> Bool {
        state.withLock { state in
            guard !state.dead else { return false }
            state.pending[id] = method
            return true
        }
    }

    @discardableResult
    func removePending(_ id: MCPRequestID) -> Bool { state.withLock { $0.pending.removeValue(forKey: id) != nil } }

    func die() -> [MCPRequestID: String] {
        state.withLock { state in
            state.dead = true
            defer { state.pending.removeAll() }
            return state.pending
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

    func reply(_ object: [String: Any]) { output.send(object, useContentLength: useContentLength) }

    func handle(_ frame: MCPJSONRPCFraming.Frame) {
        useContentLength = frame.isContentLength
        guard let message = (try? JSONSerialization.jsonObject(with: frame.payload)) as? [String: Any] else {
            return reply(OhmMCPProtocol.error(id: NSNull(), code: -32700, message: "Parse error"))
        }
        let params = message["params"] as? [String: Any]
        guard let method = message["method"] as? String else { return forwardIfLive(frame) }
        guard let rawID = message["id"] else {
            if method == "notifications/cancelled", let live = liveConnection {
                live.removePending(MCPRequestID(raw: params?["requestId"]))
                if !live.socket.write(encode(frame)) { retire(live) }
            } else if method != "notifications/initialized" {
                forwardIfLive(frame)
            }
            return
        }
        let id = MCPRequestID(raw: rawID)
        func ok(_ value: [String: Any]) { reply(OhmMCPProtocol.result(id: id.foundationValue, value)) }
        switch method {
        case "initialize":
            if let info = params?["clientInfo"] as? [String: Any] {
                clientName = (info["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                clientVersion = info["version"] as? String
            }
            ok(OhmMCPProtocol.initializeResult(params: params))
        case "ping": ok([:])
        case "tools/list":
            if (try? ensureConnection(launching: false)) != nil {
                forward(frame, id: id, method: method)
            } else {
                ok(OhmMCPProtocol.toolsListResult())
            }
        case "resources/list": ok(OhmMCPProtocol.resourcesListResult())
        case "resources/templates/list": ok(OhmMCPProtocol.resourceTemplatesListResult())
        case "tools/call", "resources/read": forward(frame, id: id, method: method)
        default:
            if liveConnection != nil {
                forward(frame, id: id, method: method)
            } else {
                reply(
                    OhmMCPProtocol.error(id: id.foundationValue, code: -32601, message: "Method not found: \(method)"))
            }
        }
    }

    func finish() {
        if let connection { retire(connection, graceful: true) }
    }

    private func retire(_ connection: BridgeConnection, graceful: Bool = false) {
        if graceful {
            if !connection.isDead { connection.socket.shutdownWrite() }
        } else {
            connection.socket.shutdown()
        }
        connection.readerDone.wait()
        connection.socket.close()
        if self.connection === connection { self.connection = nil }
    }

    private var liveConnection: BridgeConnection? {
        guard let connection, !connection.isDead else { return nil }
        return connection
    }

    private func encode(_ frame: MCPJSONRPCFraming.Frame) -> Data {
        MCPJSONRPCFraming.encodeFrame(payload: frame.payload, useContentLength: frame.isContentLength)
    }

    private func forwardIfLive(_ frame: MCPJSONRPCFraming.Frame) {
        if let live = liveConnection, !live.socket.write(encode(frame)) { retire(live) }
    }

    /// Sends a request to Ohm, connecting first; one retry covers a connection that died since the last call.
    private func forward(_ frame: MCPJSONRPCFraming.Frame, id: MCPRequestID, method: String) {
        for _ in 0..<2 {
            let live: BridgeConnection
            do {
                live = try ensureConnection()
            } catch {
                return reply(OhmMCPStdioBridge.unavailableReply(id: id, method: method, message: "\(error)"))
            }
            if live.addPending(id, method: method) {
                var removedPendingBeforeShutdown = false
                let wrote = live.socket.write(
                    encode(frame), beforeShutdown: { removedPendingBeforeShutdown = live.removePending(id) })
                if wrote { return }
                let ownsRetry = removedPendingBeforeShutdown || live.removePending(id)
                retire(live)
                if !ownsRetry { return }
                continue
            }
            retire(live)
        }
        reply(
            OhmMCPStdioBridge.unavailableReply(
                id: id, method: method, message: OhmSocketClientError.noResponse.description))
    }

    private func ensureConnection(launching: Bool = true) throws -> BridgeConnection {
        if let connection {
            if !connection.isDead { return connection }
            retire(connection)
        }
        var fd = OhmMCPStdioBridge.connectUnixSocket(path: options.socketPath)
        if fd == nil, launching, let launch = options.launchApp {
            guard launch() else {
                throw OhmSocketClientError.toolFailed("Couldn't find the Ohm app. Install Ohm, then try again.")
            }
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
            throw OhmSocketClientError.toolFailed(message)
        }
        do {
            try authenticate(fd: fd)
        } catch {
            Darwin.close(fd)
            throw error
        }
        let connection = BridgeConnection(fd: fd)
        self.connection = connection
        startReader(connection)
        return connection
    }

    private func authenticate(fd: Int32) throws {
        guard let nonce = options.nonce ?? options.keyFileURL.flatMap({ OhmUnixMCPServer.readPersistentKey(at: $0) })
        else {
            if options.keyFileURL != nil { throw OhmSocketClientError.toolFailed(OhmMCPProtocol.accessOffMessage) }
            return
        }
        OhmMCPStdioBridge.setReceiveTimeout(fd: fd, seconds: options.authTimeoutSeconds)
        defer { OhmMCPStdioBridge.setReceiveTimeout(fd: fd, seconds: 0) }
        let rejected: OhmSocketClientError =
            options.nonce == nil
            ? .toolFailed(
                "Ohm rejected this Mac's agent key. "
                    + "In Ohm Settings → Advanced → Command Line, toggle 'Use Ohm from the Command Line' off and on, "
                    + "then try again."
            )
            : .rejectedSessionKey
        try OhmMCPStdioBridge.authenticate(
            fd: fd, id: "__ohm_auth__", nonce: nonce,
            clientName: clientName ?? MCPClientIdentity.detectAncestorClientName(), clientVersion: clientVersion,
            clientPID: Int(getppid()), chatID: options.chatID, spaceID: options.spaceID, rejectedError: rejected)
    }

    /// Relays Ohm's replies to stdout; when Ohm hangs up, every request still waiting gets an error reply.
    private func startReader(_ connection: BridgeConnection) {
        let output = output
        let fallbackFraming = useContentLength
        Thread.detachNewThread {
            OhmMCPStdioBridge.readFrames(
                from: connection.socket.fd, chunkSize: 65_536,
                onFrame: { frame in
                    if let object = (try? JSONSerialization.jsonObject(with: frame.payload)) as? [String: Any],
                        let rawID = object["id"]
                    {
                        connection.removePending(MCPRequestID(raw: rawID))
                    }
                    output.sendPayload(frame.payload, useContentLength: frame.isContentLength)
                },
                onParseError: { _ in false })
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
