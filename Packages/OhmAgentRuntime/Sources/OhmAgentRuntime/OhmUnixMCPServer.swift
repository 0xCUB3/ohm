import Darwin
import Foundation
import OhmCore
import Security
import Synchronization

public enum OhmUnixMCPError: LocalizedError, Sendable, Equatable {
    case socketPathTooLong(Int)
    case directoryPermissionFailed(String)
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case authRejected

    public var errorDescription: String? {
        switch self {
        case .socketPathTooLong(let bytes):
            "Socket path is \(bytes) bytes, longer than the system limit; choose a shorter path."
        case .directoryPermissionFailed(let path):
            "Socket directory '\(path)' must be a directory owned by you and private (run: chmod 0700 \"\(path)\")."
        case .socketCreationFailed(let code): "Could not create the socket: \(String(cString: strerror(code)))."
        case .bindFailed(let code): "Could not bind the socket: \(String(cString: strerror(code)))."
        case .listenFailed(let code): "Could not listen on the socket: \(String(cString: strerror(code)))."
        case .authRejected: "The session key was rejected."
        }
    }
}

/// Shared dual JSON-RPC 2.0 framing helper supporting both `Content-Length:` headers
/// (LSP/stdio MCP) and newline-delimited JSON (Claude Code / Codex stdio MCP).
public enum MCPFramingError: Error, Sendable, Equatable {
    case headerTooLarge
    case invalidContentLength
    case bodyTooLarge
}

public enum MCPJSONRPCFraming {
    // MARK: - Types

    public struct Frame: Sendable, Equatable {
        public let payload: Data
        public let isContentLength: Bool

        public init(payload: Data, isContentLength: Bool) {
            self.payload = payload
            self.isContentLength = isContentLength
        }
    }

    // MARK: - Static Variables

    public static let maxHeaderBytes = 16 * 1024
    public static let maxBodyBytes = 4 * 1024 * 1024
    public static let maxBufferBytes = 4 * 1024 * 1024
    private static let crlfcrlf = Data("\r\n\r\n".utf8)
    private static let lflf = Data("\n\n".utf8)
    private static let contentLengthPrefix = Array("content-length:".utf8)
    private static let contentTypePrefix = Array("content-type:".utf8)

    // MARK: - Actions - Framing

    public static func extractNextFrameChecked(from buffer: inout Data) throws -> Frame? {
        while true {
            let skip = buffer.firstIndex(where: { !isASCIIWhitespace($0) }) ?? buffer.endIndex
            if skip > buffer.startIndex { buffer.removeSubrange(buffer.startIndex..<skip) }
            guard !buffer.isEmpty else { return nil }

            if hasASCIIPrefix(buffer, contentLengthPrefix) || hasASCIIPrefix(buffer, contentTypePrefix) {
                let headerWindow = buffer[..<min(buffer.count, maxHeaderBytes)]
                let headerEnd: Range<Data.Index>
                let isCRLF: Bool
                if let r = headerWindow.range(of: crlfcrlf) {
                    (headerEnd, isCRLF) = (r, true)
                } else if let r = headerWindow.range(of: lflf) {
                    (headerEnd, isCRLF) = (r, false)
                } else {
                    if buffer.count >= maxHeaderBytes { throw MCPFramingError.headerTooLarge }
                    return nil
                }

                let contentLength = try parseContentLength(in: buffer[..<headerEnd.lowerBound], isCRLF: isCRLF)
                let bodyStart = headerEnd.upperBound
                guard let length = contentLength else { throw MCPFramingError.invalidContentLength }
                if length == 0 {
                    buffer.removeSubrange(..<bodyStart)
                    continue
                }
                guard buffer.count - bodyStart >= length else { return nil }
                let payload = Data(buffer[bodyStart..<(bodyStart + length)])
                buffer.removeSubrange(..<(bodyStart + length))
                return Frame(payload: payload, isContentLength: true)
            }

            if let nl = buffer.firstIndex(of: 0x0A) {
                guard nl <= maxBodyBytes else { throw MCPFramingError.bodyTooLarge }
                let raw = buffer[buffer.startIndex..<nl]
                let (start, end) = trimASCII(raw, horizontalOnly: false)
                let payload: Data
                if start < end, buffer[start] >= 0x80 || buffer[buffer.index(before: end)] >= 0x80 {
                    payload = Data(
                        String(decoding: buffer[start..<end], as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines).utf8)
                } else {
                    payload = start < end ? Data(buffer[start..<end]) : Data()
                }
                buffer.removeSubrange(..<buffer.index(after: nl))
                if payload.isEmpty { continue }
                guard payload.count <= maxBodyBytes else { throw MCPFramingError.bodyTooLarge }
                return Frame(payload: payload, isContentLength: false)
            }

            if buffer.count > maxBodyBytes { throw MCPFramingError.bodyTooLarge }
            return nil
        }
    }

    public static func encodeFrame(payload: Data, useContentLength: Bool) -> Data {
        var out = Data(capacity: payload.count + (useContentLength ? 32 : 1))
        if useContentLength { out.append(contentsOf: "Content-Length: \(payload.count)\r\n\r\n".utf8) }
        out.append(payload)
        if !useContentLength { out.append(0x0A) }
        return out
    }

    private static func isASCIIWhitespace(_ byte: UInt8, horizontalOnly: Bool = false) -> Bool {
        byte == 0x20 || byte == 0x09 || (!horizontalOnly && (byte == 0x0A || byte == 0x0D))
    }

    private static func trimASCII(_ slice: Data.SubSequence, horizontalOnly: Bool) -> (Data.Index, Data.Index) {
        var start = slice.startIndex
        var end = slice.endIndex
        while start < end, isASCIIWhitespace(slice[start], horizontalOnly: horizontalOnly) {
            start = slice.index(after: start)
        }
        while end > start, isASCIIWhitespace(slice[slice.index(before: end)], horizontalOnly: horizontalOnly) {
            end = slice.index(before: end)
        }
        return (start, end)
    }

    private static func hasASCIIPrefix(_ bytes: Data.SubSequence, _ lowerPrefix: [UInt8]) -> Bool {
        guard bytes.count >= lowerPrefix.count else { return false }
        var idx = bytes.startIndex
        for target in lowerPrefix {
            let b = bytes[idx]
            if ((b >= 0x41 && b <= 0x5A) ? (b + 32) : b) != target { return false }
            idx = bytes.index(after: idx)
        }
        return true
    }

    private static func parseContentLength(in header: Data.SubSequence, isCRLF: Bool) throws -> Int? {
        var contentLength: Int?
        var lineStart = header.startIndex
        while lineStart <= header.endIndex {
            let lineEnd = header[lineStart...].firstIndex(of: 0x0A) ?? header.endIndex
            let rawEnd =
                (isCRLF && lineEnd > lineStart && header[header.index(before: lineEnd)] == 0x0D)
                ? header.index(before: lineEnd) : lineEnd
            let (start, end) = trimASCII(header[lineStart..<rawEnd], horizontalOnly: true)
            let line = header[start..<end]
            if hasASCIIPrefix(line, contentLengthPrefix) {
                let valueStart = line.index(line.startIndex, offsetBy: contentLengthPrefix.count)
                let (vs, ve) = trimASCII(header[valueStart..<end], horizontalOnly: true)
                guard let parsed = Int(String(decoding: header[vs..<ve], as: UTF8.self)),
                    parsed >= 0, parsed <= maxBodyBytes
                else { throw MCPFramingError.invalidContentLength }
                contentLength = parsed
            }
            guard lineEnd < header.endIndex else { break }
            lineStart = header.index(after: lineEnd)
        }
        return contentLength
    }
}

/// Zero-TCP `AF_UNIX` MCP JSON-RPC 2.0 server listening only on a `0600` socket inside an
/// owner-only `0700` directory. Verifies peer UID via `getpeereid` + `LOCAL_PEERPID` + `LOCAL_PEERTOKEN`
/// and requires a 256-bit key handshake (`ohm_auth`) when enabled.
///
/// Two modes:
/// - Shared dispatcher (`init(socketURL:dispatcher:...)`): every connection drives one `AgentToolDispatcher`
///   (Ohm-spawned Ask harnesses with an ephemeral nonce).
/// - Per-client (`init(socketURL:sessionNonce:dispatcherFactory:...)`): each external app gets its own lazily
///   created dispatcher (loop breaker, attached tabs, REPL scope), allocated on its first authenticated call.
public actor OhmUnixMCPServer {
    // MARK: - Static Variables

    public static let appBundleIdentifier = "app.ohm.browser"

    public static var defaultSocketURL: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Ohm/run/mcp.sock", isDirectory: false)
    }

    /// `~/Library/Application Support/Ohm/run/mcp.key`: the `0600` key external clients read instead of a `--nonce`.
    public static var defaultKeyURL: URL {
        defaultSocketURL.deletingLastPathComponent().appendingPathComponent("mcp.key", isDirectory: false)
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    // MARK: - Variables

    public let socketURL: URL
    /// The shared dispatcher, or nil when each client gets its own from `dispatcherFactory`.
    public let dispatcher: AgentToolDispatcher?
    public var sessionNonce: String { serveContext.expectedNonce }
    public var requireNonceHandshake: Bool { serveContext.requireNonceHandshake }
    public var preAuthTimeoutSeconds: TimeInterval { serveContext.preAuthTimeoutSeconds }
    /// Serves the Ask orchestration tools and `ask_question`. Only Ohm's per-thread Ask sockets set this.
    public var allowWorkspaceTools: Bool { serveContext.allowWorkspaceTools }
    private let serveContext: ServeContext
    private let acceptQueue = DispatchQueue(label: "ohm.unix.mcp.accept", attributes: .concurrent)
    private let registry = ClientRegistry()
    private var serverFD: Int32 = -1
    private var boundSocketPath: String?
    private var boundSocketIdentity: (dev: dev_t, ino: ino_t)?
    private var acceptSource: DispatchSourceRead?

    public var isListening: Bool { serverFD >= 0 }

    /// Authenticated connections, oldest first.
    public nonisolated var connectedClients: [MCPConnectedClient] { registry.connectedClients() }

    /// True while any client session currently has at least one in-flight MCP request.
    public nonisolated var hasActiveRequests: Bool { registry.hasActiveRequests() }

    /// Whether the person stopped every client.
    public nonisolated var isStopped: Bool { registry.isEveryoneStopped }

    // MARK: - Initializers

    private init(
        socketURL: URL, dispatcher: AgentToolDispatcher?, dispatcherSource: DispatcherSource,
        sessionNonce: String, requireNonceHandshake: Bool, preAuthTimeoutSeconds: TimeInterval,
        allowWorkspaceTools: Bool,
        excludedToolNamesProvider: @escaping @Sendable () async -> Set<String>,
        policyContextProvider: @escaping @Sendable () async -> AgentPolicyContext,
        targetTabPolicyContextProvider: (@Sendable (UUID?) async -> AgentPolicyContext)?,
        clientAuthorizationHandler: (@Sendable (MCPClientIdentity) async -> MCPClientAuthDecision)?,
        onClientConnectionsChanged: (@Sendable ([MCPConnectedClient]) -> Void)?,
        onChatPages: (@Sendable (_ chatID: UUID, _ takenOut: [String]) async -> Void)?
    ) {
        self.socketURL = socketURL.standardizedFileURL
        self.dispatcher = dispatcher
        self.serveContext = ServeContext(
            registry: registry, acceptQueue: acceptQueue, dispatcherSource: dispatcherSource,
            allowWorkspaceTools: allowWorkspaceTools,
            excludedToolNamesProvider: excludedToolNamesProvider, expectedNonce: sessionNonce,
            requireNonceHandshake: requireNonceHandshake, preAuthTimeoutSeconds: max(0.05, preAuthTimeoutSeconds),
            policyContextProvider: policyContextProvider,
            targetTabPolicyContextProvider: targetTabPolicyContextProvider,
            clientAuthorizationHandler: clientAuthorizationHandler,
            onClientConnectionsChanged: onClientConnectionsChanged, onChatPages: onChatPages)
    }

    public init(
        socketURL: URL = OhmUnixMCPServer.defaultSocketURL,
        dispatcher: AgentToolDispatcher,
        sessionNonce: String = OhmUnixMCPServer.generate256BitNonce(),
        requireNonceHandshake: Bool = true,
        preAuthTimeoutSeconds: TimeInterval = 5.0,
        policyContextProvider: @escaping @Sendable () async -> AgentPolicyContext = { AgentPolicyContext() },
        targetTabPolicyContextProvider: (@Sendable (UUID?) async -> AgentPolicyContext)? = nil,
        clientAuthorizationHandler: (@Sendable (MCPClientIdentity) async -> MCPClientAuthDecision)? = nil,
        onClientConnectionsChanged: (@Sendable ([MCPConnectedClient]) -> Void)? = nil,
        allowWorkspaceTools: Bool = false,
        excludedToolNamesProvider: @escaping @Sendable () async -> Set<String> = { [] }
    ) {
        self.init(
            socketURL: socketURL, dispatcher: dispatcher, dispatcherSource: .shared(dispatcher),
            sessionNonce: sessionNonce, requireNonceHandshake: requireNonceHandshake,
            preAuthTimeoutSeconds: preAuthTimeoutSeconds, allowWorkspaceTools: allowWorkspaceTools,
            excludedToolNamesProvider: excludedToolNamesProvider,
            policyContextProvider: policyContextProvider,
            targetTabPolicyContextProvider: targetTabPolicyContextProvider,
            clientAuthorizationHandler: clientAuthorizationHandler,
            onClientConnectionsChanged: onClientConnectionsChanged, onChatPages: nil)
    }

    /// Per-client mode for external apps. Binding allocates no dispatcher, REPL, or memory state; `dispatcherFactory`
    /// runs once per connection, on its first authenticated `tools/call` or `resources/read`.
    /// Pass `sessionNonce: try OhmUnixMCPServer.loadOrCreatePersistentKey()` for the zero-config default socket.
    public init(
        socketURL: URL = OhmUnixMCPServer.defaultSocketURL,
        sessionNonce: String,
        requireNonceHandshake: Bool = true,
        preAuthTimeoutSeconds: TimeInterval = 5.0,
        dispatcherFactory: @escaping @Sendable (_ clientInfo: MCPClientIdentity) async -> AgentToolDispatcher,
        clientAuthorizationHandler: (@Sendable (MCPClientIdentity) async -> MCPClientAuthDecision)? = nil,
        onClientConnectionsChanged: (@Sendable ([MCPConnectedClient]) -> Void)? = nil,
        onChatPages: (@Sendable (_ chatID: UUID, _ takenOut: [String]) async -> Void)? = nil,
        policyContextProvider: @escaping @Sendable () async -> AgentPolicyContext = { AgentPolicyContext() },
        targetTabPolicyContextProvider: (@Sendable (UUID?) async -> AgentPolicyContext)? = nil
    ) {
        self.init(
            socketURL: socketURL, dispatcher: nil, dispatcherSource: .factory(dispatcherFactory),
            sessionNonce: sessionNonce, requireNonceHandshake: requireNonceHandshake,
            preAuthTimeoutSeconds: preAuthTimeoutSeconds, allowWorkspaceTools: false,
            excludedToolNamesProvider: { [] },
            policyContextProvider: policyContextProvider,
            targetTabPolicyContextProvider: targetTabPolicyContextProvider,
            clientAuthorizationHandler: clientAuthorizationHandler,
            onClientConnectionsChanged: onClientConnectionsChanged, onChatPages: onChatPages)
    }

    // MARK: - Actions - Persistent Key

    public static func generate256BitNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        }
        return String(unsafeUninitializedCapacity: 64) { out in
            for i in bytes.indices {
                out[i * 2] = hexDigits[Int(bytes[i] >> 4)]
                out[i * 2 + 1] = hexDigits[Int(bytes[i] & 0x0F)]
            }
            return 64
        }
    }

    /// The key at `url` when it is a regular `0600` file owned by you holding 64 hex characters; nil otherwise.
    public static func readPersistentKey(at url: URL = OhmUnixMCPServer.defaultKeyURL) -> String? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(),
            (st.st_mode & 0o077) == 0, st.st_size <= 256
        else { return nil }
        var bytes = [UInt8](repeating: 0, count: 256)
        let n = read(fd, &bytes, bytes.count)
        guard n > 0 else { return nil }
        let key = String(decoding: bytes[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidKey(key) ? key : nil
    }

    /// Returns the persistent key, creating it atomically (`0600`, inside the private `0700` `run/` directory) when
    /// missing. A key with loose permissions is treated as leaked and replaced.
    public static func loadOrCreatePersistentKey(at url: URL = OhmUnixMCPServer.defaultKeyURL) throws -> String {
        let dir = url.deletingLastPathComponent()
        try ensurePrivateDirectory(dir)
        if let existing = readPersistentKey(at: url) { return existing }
        var st = stat()
        if lstat(url.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG else { throw OhmUnixMCPError.bindFailed(EEXIST) }
            unlink(url.path)
        }
        let key = generate256BitNonce()
        let tmp = dir.appendingPathComponent(".mcp.key.\(getpid()).\(UUID().uuidString.prefix(8))")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw OhmUnixMCPError.directoryPermissionFailed(dir.path) }
        let written = OhmMCPStdioBridge.writeAll(fd: fd, data: Data((key + "\n").utf8))
        fchmod(fd, 0o600)
        fsync(fd)
        close(fd)
        defer { unlink(tmp.path) }
        guard written else { throw OhmUnixMCPError.directoryPermissionFailed(dir.path) }
        // `link` fails if another process created the key first; then that key wins.
        if link(tmp.path, url.path) != 0, let winner = readPersistentKey(at: url) { return winner }
        guard let stored = readPersistentKey(at: url) else {
            throw OhmUnixMCPError.directoryPermissionFailed(dir.path)
        }
        return stored
    }

    static func isValidKey(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Creates `dirURL` as `0700` when missing; otherwise requires an owner-only directory you own.
    static func ensurePrivateDirectory(_ dirURL: URL) throws {
        var dirStat = stat()
        if lstat(dirURL.path, &dirStat) != 0 {
            guard errno == ENOENT else { throw OhmUnixMCPError.directoryPermissionFailed(dirURL.path) }
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            guard chmod(dirURL.path, 0o700) == 0, lstat(dirURL.path, &dirStat) == 0 else {
                throw OhmUnixMCPError.directoryPermissionFailed(dirURL.path)
            }
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR, dirStat.st_uid == geteuid(), (dirStat.st_mode & 0o077) == 0 else {
            throw OhmUnixMCPError.directoryPermissionFailed(dirURL.path)
        }
    }

    // MARK: - Actions - Lifecycle

    /// Lazily creates the `0700` parent directory and binds the `0600` `AF_UNIX` stream socket.
    public func start() throws {
        guard serverFD < 0 else { return }
        try Self.ensurePrivateDirectory(socketURL.deletingLastPathComponent())
        guard UnixSocket.fits(socketURL.path) else {
            throw OhmUnixMCPError.socketPathTooLong(socketURL.path.utf8CString.count)
        }

        var existingSockStat = stat()
        if lstat(socketURL.path, &existingSockStat) == 0 {
            guard (existingSockStat.st_mode & S_IFMT) == S_IFSOCK else { throw OhmUnixMCPError.bindFailed(EEXIST) }
            guard existingSockStat.st_uid == geteuid() else { throw OhmUnixMCPError.bindFailed(EPERM) }
            if Self.isListeningSocket(at: socketURL.path) { throw OhmUnixMCPError.bindFailed(EADDRINUSE) }
            _ = Self.unlinkIfMatching(
                path: socketURL.path, identity: (dev: existingSockStat.st_dev, ino: existingSockStat.st_ino))
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OhmUnixMCPError.socketCreationFailed(errno) }
        guard UnixSocket.bind(fd, to: socketURL.path) else {
            let err = errno
            close(fd)
            throw OhmUnixMCPError.bindFailed(err)
        }

        var boundStat = stat()
        boundSocketPath = socketURL.path
        boundSocketIdentity =
            lstat(socketURL.path, &boundStat) == 0 && (boundStat.st_mode & S_IFMT) == S_IFSOCK
            ? (dev: boundStat.st_dev, ino: boundStat.st_ino) : nil
        chmod(socketURL.path, 0o600)

        guard Darwin.listen(fd, 128) == 0 else {
            let err = errno
            close(fd)
            unlinkBoundSocket()
            throw OhmUnixMCPError.listenFailed(err)
        }

        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        serverFD = fd
        registry.resume()

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.acceptPendingClients() }
        }
        // The descriptor may go only once nothing watches it, which `cancel` alone doesn't wait for.
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
    }

    /// Cancels every currently in-flight MCP request on this server without closing the persistent socket.
    public func cancelAllInFlightRequests() { registry.cancelAllInFlight() }

    /// Returns the tokens of currently in-flight `tools/call` and `resources/read` requests.
    public func inFlightToolTokens() -> Set<UUID> { registry.inFlightToolTokens() }

    /// Cancels and answers only the in-flight `tools/call` and `resources/read` requests matching `tokens`, keeping
    /// the persistent socket open and leaving newer requests untouched.
    public func interruptInFlightRequestsForSteer(tokens: Set<UUID>) {
        registry.interruptInFlightForSteer(tokens: tokens)
    }

    public func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        serverFD = -1
        registry.shutdownAllAndAdvanceGeneration()
        unlinkBoundSocket()
    }

    private func unlinkBoundSocket() {
        defer {
            boundSocketPath = nil
            boundSocketIdentity = nil
        }
        guard let boundPath = boundSocketPath else { return }
        _ = Self.unlinkIfMatching(path: boundPath, identity: boundSocketIdentity)
    }

    static func unlinkIfMatching(path: String, identity: (dev: dev_t, ino: ino_t)?) -> Bool {
        guard let identity else { return false }
        var sockStat = stat()
        guard lstat(path, &sockStat) == 0, (sockStat.st_mode & S_IFMT) == S_IFSOCK,
            sockStat.st_uid == geteuid(), sockStat.st_dev == identity.dev, sockStat.st_ino == identity.ino
        else { return false }
        return unlink(path) == 0
    }

    private static func isListeningSocket(at path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        if UnixSocket.connect(fd, to: path) { return true }
        // Only treat ECONNREFUSED/ENOENT as a confirmed stale socket; any other error stays fail-closed.
        return errno != ECONNREFUSED && errno != ENOENT
    }

    // MARK: - Actions - Client Control

    /// Answers every in-flight call with `stopped_by_user`, drops every connection, and keeps answering later calls the
    /// same way (so agents stop retrying) until `resumeClients()` or the next `start()`.
    public nonisolated func stopAllClients() {
        registry.stopEveryone()
        serveContext.notifyClientsChanged()
    }

    /// Drops one client; its later calls (same `ohm mcp` process) get `stopped_by_user` until `resumeClients()`.
    @discardableResult
    public nonisolated func disconnectClient(id: UUID) -> Bool {
        let found = registry.stop(connectionID: id)
        serveContext.notifyClientsChanged()
        return found
    }

    /// Lets stopped clients call tools again.
    public nonisolated func resumeClients() { registry.resume() }

    // MARK: - Actions - Client Handling & Peer Verification

    private func acceptPendingClients() {
        guard serverFD >= 0 else { return }
        let expectedGen = registry.currentGeneration()
        let context = serveContext
        while true {
            var peerAddr = sockaddr_un()
            var peerLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &peerAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.accept(serverFD, $0, &peerLen) }
            }
            if clientFD < 0 { break }
            guard Self.verifyPeerCredentials(clientFD: clientFD) else {
                close(clientFD)
                continue
            }
            let session = ClientSession(fd: clientFD, peerPID: Self.peerPID(clientFD: clientFD))
            guard registry.register(session, expectedGeneration: expectedGen) else {
                close(clientFD)
                break
            }
            acceptQueue.async { Self.serveClient(session: session, context: context) }
        }
    }

    /// Keeps an agent Ohm started from reaching the person's tabs around its chat's rules, through a shell of its own
    /// that runs `ohm`. Its chat has tools of its own for that.
    public static func admission(of client: MCPClientIdentity) -> MCPClientAuthDecision {
        guard SubprocessLifecycle.belongsToAgent(client.peerPID) else { return .allow }
        return .deny(
            reason: "This shell belongs to an Ask chat in Ohm. Use the chat's own `ohm` tools instead of the command.")
    }

    /// Verifies same-UID peer via `getpeereid`, `LOCAL_PEERPID`, and `LOCAL_PEERTOKEN`.
    public static func verifyPeerCredentials(clientFD: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(clientFD, &uid, &gid) == 0, uid == geteuid(), peerPID(clientFD: clientFD) > 0 else {
            return false
        }
        var auditToken = audit_token_t()
        var tokenLen = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(clientFD, SOL_LOCAL, LOCAL_PEERTOKEN, &auditToken, &tokenLen) == 0,
            tokenLen == socklen_t(MemoryLayout<audit_token_t>.size)
        else { return false }
        // In Mach audit_token_t, val.1 is effective UID.
        return uid_t(auditToken.val.1) == geteuid()
    }

    private static func peerPID(clientFD: Int32) -> pid_t {
        var peerPID: pid_t = 0
        var pidLen = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(clientFD, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &pidLen) == 0 ? peerPID : 0
    }

    private static func nonEmptyPrefix(_ raw: Any?, _ max: Int) -> String? {
        guard let str = raw as? String, !str.isEmpty else { return nil }
        return str.count <= max ? str : String(str.prefix(max))
    }

    private static func serveClient(
        session: ClientSession, context: ServeContext,
        initialAuthenticated: Bool = false, initialBuffer: Data = Data()
    ) {
        let clientFD = session.socket.fd
        // Ensure blocking reads on accepted socket; a client that hangs up mid-reply must not SIGPIPE the app.
        let flags = fcntl(clientFD, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK) }
        let inFlight = DispatchGroup()
        var handedOffToAuth = false
        let closeSession: @Sendable () -> Void = {
            session.cancelAllInFlight()
            context.registry.close(session)
            context.notifyClientsChanged()
        }
        defer {
            if !handedOffToAuth {
                session.cancelAllInFlight()
                inFlight.wait()
                context.registry.close(session)
                context.notifyClientsChanged()
            }
        }

        var isAuthenticated = initialAuthenticated || !context.requireNonceHandshake
        if isAuthenticated && !initialAuthenticated {
            session.authenticate(MCPClientIdentity(connectionID: session.id, peerPID: session.peerPID))
            context.notifyClientsChanged()
        }
        let authDeadline = Date().addingTimeInterval(context.preAuthTimeoutSeconds)
        var buffer = initialBuffer
        var chunk = [UInt8](repeating: 0, count: 8_192)
        var shouldRead = buffer.isEmpty

        while true {
            if shouldRead {
                if !isAuthenticated {
                    let remainingMs = Int32(max(0, ceil(authDeadline.timeIntervalSinceNow * 1_000.0)))
                    guard remainingMs > 0 else { return }
                    var pfd = pollfd(fd: clientFD, events: Int16(POLLIN), revents: 0)
                    let pollRes = Darwin.poll(&pfd, 1, remainingMs)
                    if pollRes < 0 {
                        if errno == EINTR { continue }
                        return
                    }
                    if pollRes == 0 { return }
                }

                let n = Darwin.read(clientFD, &chunk, chunk.count)
                if n == 0 {
                    // A half-close (`OhmMCPStdioBridge` when its stdin ends) still reads replies: let in-flight
                    // requests answer, cancelling them (in the defer) only once the client hangs up fully.
                    while inFlight.wait(timeout: .now() + .milliseconds(200)) == .timedOut, !peerHungUp(clientFD) {}
                    break
                }
                if n < 0 { break }
                guard n <= MCPJSONRPCFraming.maxBufferBytes - buffer.count else { return }
                buffer.append(contentsOf: chunk[0..<n])
            }
            shouldRead = true

            while true {
                let frame: MCPJSONRPCFraming.Frame?
                do { frame = try MCPJSONRPCFraming.extractNextFrameChecked(from: &buffer) } catch { return }
                guard let frame else { break }
                let useContentLength = frame.isContentLength
                guard let req = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] else {
                    session.sendError(
                        id: NSNull(), code: -32700, message: "Parse error", useContentLength: useContentLength)
                    continue
                }

                let method = (req["method"] as? String) ?? ""
                let params = req["params"] as? [String: Any]
                guard let rawID = req["id"] else {
                    if method == "notifications/cancelled", isAuthenticated {
                        session.cancel(MCPRequestID(raw: params?["requestId"]))
                    }
                    continue
                }
                let rpcID = MCPRequestID(raw: rawID)

                if method == "ohm_auth" {
                    let provided = (params?["nonce"] as? String) ?? ""
                    guard constantTimeEquals(provided, context.expectedNonce) else {
                        session.sendError(
                            id: rpcID.foundationValue, code: -32001, message: "Invalid session nonce",
                            useContentLength: useContentLength)
                        return
                    }
                    let identity = MCPClientIdentity(
                        connectionID: session.id,
                        clientName: nonEmptyPrefix(params?["clientName"], 120),
                        clientVersion: nonEmptyPrefix(params?["clientVersion"], 60),
                        clientPID: (params?["clientPID"] as? NSNumber)?.int32Value,
                        peerPID: session.peerPID,
                        chatID: (params?["chatID"] as? String).flatMap(UUID.init(uuidString:)),
                        spaceID: (params?["spaceID"] as? String).flatMap(UUID.init(uuidString:)))
                    let sendAuthOK: @Sendable () -> Void = {
                        session.authenticate(identity)
                        context.notifyClientsChanged()
                        session.send(
                            OhmMCPProtocol.result(
                                id: rpcID.foundationValue,
                                ["authenticated": true, "connectionID": session.id.uuidString]),
                            useContentLength: useContentLength)
                    }
                    if let handler = context.clientAuthorizationHandler {
                        let remainingBuffer = buffer
                        handedOffToAuth = true
                        Task {
                            let decision = await handler(identity)
                            guard context.registry.contains(session) else { return closeSession() }
                            if case .deny(let reason) = decision {
                                session.sendError(
                                    id: rpcID.foundationValue, code: -32003, message: reason,
                                    useContentLength: useContentLength)
                                return closeSession()
                            }
                            sendAuthOK()
                            context.acceptQueue.async {
                                Self.serveClient(
                                    session: session, context: context,
                                    initialAuthenticated: true, initialBuffer: remainingBuffer)
                            }
                        }
                        return
                    }
                    isAuthenticated = true
                    sendAuthOK()
                    continue
                }

                if !isAuthenticated {
                    session.sendError(
                        id: rpcID.foundationValue, code: -32001,
                        message: "Unauthorized: ohm_auth nonce handshake required", useContentLength: useContentLength)
                    return
                }

                // Requests run concurrently so a harness's parallel tool calls take 1x, not Nx.
                let boxedParams = SendableParams(params)
                inFlight.enter()
                let launchedToken = session.launch(id: rpcID, method: method, useContentLength: useContentLength) {
                    token in
                    defer {
                        _ = session.finish(rpcID, token: token)
                        inFlight.leave()
                    }
                    let response = await handleMCPMethod(
                        method: method, id: rpcID.foundationValue, params: boxedParams.value,
                        session: session, context: context)
                    // A cancelled or revoked request was already settled; per MCP, cancelled ones get no reply.
                    if session.finish(rpcID, token: token) {
                        session.send(response, useContentLength: useContentLength)
                    }
                }
                if launchedToken == nil {
                    inFlight.leave()
                    session.sendError(
                        id: rpcID.foundationValue, code: -32600, message: "Duplicate active request id",
                        useContentLength: useContentLength)
                }
            }
        }
    }

    /// True once the peer can no longer read replies: a full close or our own shutdown, not a `SHUT_WR` half-close.
    static func peerHungUp(_ fd: Int32) -> Bool {
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        return Darwin.poll(&pfd, 1, 0) != 0 && pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0
    }

    private struct SendableParams: @unchecked Sendable {
        let value: [String: Any]?
        init(_ value: [String: Any]?) { self.value = value }
    }

    private static func handleMCPMethod(
        method: String, id: Any, params: [String: Any]?, session: ClientSession, context: ServeContext
    ) async -> [String: Any] {
        switch method {
        case "initialize":
            return OhmMCPProtocol.result(id: id, OhmMCPProtocol.initializeResult(params: params, pack: context.pack))
        case "notifications/initialized", "initialized":
            return OhmMCPProtocol.result(id: id, [String: Any]())
        case "ping":
            let mode = await context.policyContextProvider().currentPermissions().mode
            return OhmMCPProtocol.result(id: id, ["permissionMode": mode.rawValue, "permissionTitle": mode.title])
        case OhmMCPProtocol.chatPagesMethod where context.onChatPages != nil:
            guard let chatID = (params?["chatID"] as? String).flatMap(UUID.init(uuidString:)),
                let pages = params?["pages"] as? [String]
            else { return OhmMCPProtocol.error(id: id, code: -32602, message: "Missing chatID or pages") }
            await context.onChatPages?(chatID, pages)
            return OhmMCPProtocol.result(id: id, [String: Any]())
        case "tools/list":
            let excluded = await context.excludedToolNamesProvider()
            return OhmMCPProtocol.result(
                id: id,
                OhmMCPProtocol.toolsListResult(
                    includeWorkspaceTools: context.allowWorkspaceTools, excludedTools: excluded,
                    pack: context.pack))
        case "resources/list":
            return OhmMCPProtocol.result(id: id, OhmMCPProtocol.resourcesListResult())
        case "resources/templates/list":
            return OhmMCPProtocol.result(id: id, OhmMCPProtocol.resourceTemplatesListResult())
        case "tools/call":
            guard let name = params?["name"] as? String, !name.isEmpty else {
                return OhmMCPProtocol.error(id: id, code: -32602, message: "Missing tool name")
            }
            let excluded = await context.excludedToolNamesProvider()
            let isAllowed: (String) -> Bool = { context.toolNames.contains($0) && !excluded.contains($0) }
            func unknownToolError(_ unknown: String) async -> [String: Any] {
                let policy = await context.policy(targetTabID: nil)
                let mode = await policy.currentPermissions().mode
                let hint = AgentToolDispatcher.unknownToolHint(
                    for: unknown, allowedToolNames: context.toolNames.subtracting(excluded),
                    allowInternalAskTools: policy.allowInternalAskTools,
                    isPrivateSpace: policy.isPrivateSpace, isReadOnlyMode: mode == .look)
                let msg = hint.map { "Tool not found: \(unknown). \($0)" } ?? "Tool not found: \(unknown)"
                return OhmMCPProtocol.error(id: id, code: -32601, message: msg)
            }
            guard isAllowed(name) else {
                return await unknownToolError(name)
            }
            guard !context.registry.isStopped(peer: session.peerPID) else {
                return OhmMCPProtocol.stoppedReply(id: id, method: method)
            }
            var args = (params?["arguments"] as? [String: Any]) ?? [:]
            var targetArgs = args
            // MCP clients get compact JPEG screenshots unless they ask for PNG (including through `tool_call`).
            if name == AgentToolCatalog.toolCallToolName,
                let nestedName = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !nestedName.isEmpty
            {
                guard nestedName != AgentToolCatalog.toolCallToolName, isAllowed(nestedName) else {
                    return await unknownToolError(nestedName)
                }
                var nestedArgs = (args["arguments"] as? [String: Any]) ?? [:]
                if nestedName == "browser_screenshot"
                    || (nestedName == "device" && (nestedArgs["action"] as? String)?.lowercased() == "screenshot"),
                    nestedArgs["format"] == nil
                {
                    nestedArgs["format"] = "jpeg"
                    args["arguments"] = nestedArgs
                }
                targetArgs = nestedArgs
            } else if name == "browser_screenshot"
                || (name == "device" && (args["action"] as? String)?.lowercased() == "screenshot"),
                args["format"] == nil
            {
                args["format"] = "jpeg"
                targetArgs = args
            }
            let targetTabID = ((targetArgs["tabID"] ?? targetArgs["tabId"] ?? targetArgs["tab_id"]) as? String).flatMap(
                UUID.init(uuidString:))
            let policy = await context.policy(targetTabID: targetTabID).withExcludedToolNames(excluded)
            let dispatcher = await session.dispatcher(from: context.dispatcherSource)
            if !context.allowWorkspaceTools { await dispatcher.restrictTools(to: context.toolNames) }
            let result = await dispatcher.dispatch(
                AgentToolCall(name: name, argumentsJSON: OhmJSON.string(args)), context: policy)
            let wantsStructured = (params?["structured"] as? Bool) == true
            return OhmMCPProtocol.result(id: id, OhmMCPProtocol.toolCallResult(result, compact: !wantsStructured))
        case "resources/read":
            guard !context.registry.isStopped(peer: session.peerPID) else {
                return OhmMCPProtocol.stoppedReply(id: id, method: method)
            }
            guard let uri = params?["uri"] as? String, !uri.isEmpty else {
                return OhmMCPProtocol.error(id: id, code: -32602, message: "Missing resource uri")
            }
            let policy = await context.policy(targetTabID: AgentToolDispatcher.tabID(inResourceURI: uri))
            let dispatcher = await session.dispatcher(from: context.dispatcherSource)
            do {
                let content = try await dispatcher.readResource(uri: uri, context: policy)
                return OhmMCPProtocol.result(
                    id: id, ["contents": [["uri": content.uri, "mimeType": content.mimeType, "text": content.text]]])
            } catch {
                return OhmMCPProtocol.error(id: id, code: -32002, message: OhmSocketClient.plainMessage("\(error)"))
            }
        default:
            return OhmMCPProtocol.error(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.utf8
        let b = rhs.utf8
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}

// MARK: - Per-Connection State

private enum DispatcherSource: Sendable {
    case shared(AgentToolDispatcher)
    case factory(@Sendable (MCPClientIdentity) async -> AgentToolDispatcher)
}

private struct ServeContext: Sendable {
    // MARK: - Variables

    let registry: ClientRegistry
    let acceptQueue: DispatchQueue
    let dispatcherSource: DispatcherSource
    let allowWorkspaceTools: Bool
    let excludedToolNamesProvider: @Sendable () async -> Set<String>
    let expectedNonce: String
    let requireNonceHandshake: Bool
    let preAuthTimeoutSeconds: TimeInterval
    let policyContextProvider: @Sendable () async -> AgentPolicyContext
    let targetTabPolicyContextProvider: (@Sendable (UUID?) async -> AgentPolicyContext)?
    let clientAuthorizationHandler: (@Sendable (MCPClientIdentity) async -> MCPClientAuthDecision)?
    let onClientConnectionsChanged: (@Sendable ([MCPConnectedClient]) -> Void)?
    let onChatPages: (@Sendable (_ chatID: UUID, _ takenOut: [String]) async -> Void)?

    /// What this socket says its tools do: a chat's own pack, or the current one for other apps.
    var pack: AskPack {
        switch dispatcherSource {
        case .shared(let dispatcher): dispatcher.pack
        case .factory: .current
        }
    }

    /// The tools this socket lists and accepts.
    var toolNames: Set<String> {
        allowWorkspaceTools ? AgentToolCatalog.askMCPToolNames : AgentToolCatalog.mcpToolNames
    }

    // MARK: - Actions - Policy & Notifications

    func policy(targetTabID: UUID?) async -> AgentPolicyContext {
        let base: AgentPolicyContext
        if let targetTabPolicyContextProvider {
            base = await targetTabPolicyContextProvider(targetTabID)
        } else {
            base = await policyContextProvider()
        }
        return AgentPolicyContext(
            isPrivateSpace: base.isPrivateSpace,
            trustDialMode: base.trustDialMode,
            autoStartDriving: base.autoStartDriving,
            isHumanDirectAction: base.isHumanDirectAction,
            computerUseEnabled: base.computerUseEnabled,
            allowInternalAskTools: allowWorkspaceTools && base.allowInternalAskTools,
            memoryAccess: base.memoryAccess,
            approvalHandler: base.approvalHandler,
            workspaceApprovalHandler: base.workspaceApprovalHandler,
            onWorkspaceBound: base.onWorkspaceBound,
            permissions: base.permissions,
            onVaultUsed: base.onVaultUsed,
            excludedToolNames: base.excludedToolNames
        )
    }

    func notifyClientsChanged() { onClientConnectionsChanged?(registry.connectedClients()) }
}

/// One accepted socket. Owns its descriptor (closed exactly once after active writers drain), its lazily created
/// dispatcher, and the tasks of its in-flight requests, so cancellation and Stop can settle each request exactly once.
final class ClientSession: Sendable {
    // MARK: - Types

    private struct InFlight: Sendable {
        let token: UUID
        let task: Task<Void, Never>
        let method: String
        let useContentLength: Bool
    }

    private struct State: Sendable {
        var identity: MCPClientIdentity?
        var dispatcherTask: Task<AgentToolDispatcher, Never>?
        var inFlight: [MCPRequestID: InFlight] = [:]
    }

    // MARK: - Variables

    let id = UUID()
    let socket: SharedSocket
    let peerPID: pid_t
    let connectedAt = Date()
    private let state = Mutex(State())

    var identity: MCPClientIdentity? { state.withLock { $0.identity } }
    var hasInFlightRequests: Bool { state.withLock { !$0.inFlight.isEmpty } }

    // MARK: - Initializers

    init(fd: Int32, peerPID: pid_t) {
        socket = SharedSocket(fd: fd)
        self.peerPID = peerPID
        SubprocessLifecycle.configureBoundedSocket(fd: fd, sendTimeoutSeconds: 10)
    }

    // MARK: - Actions - Messaging & Requests

    func authenticate(_ identity: MCPClientIdentity) { state.withLock { $0.identity = identity } }

    func send(_ object: [String: Any], useContentLength: Bool) {
        guard let body = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return
        }
        socket.write(MCPJSONRPCFraming.encodeFrame(payload: body, useContentLength: useContentLength))
    }

    func sendError(id: Any, code: Int, message: String, useContentLength: Bool) {
        send(OhmMCPProtocol.error(id: id, code: code, message: message), useContentLength: useContentLength)
    }

    fileprivate func dispatcher(from source: DispatcherSource) async -> AgentToolDispatcher {
        switch source {
        case .shared(let dispatcher):
            return dispatcher
        case .factory(let make):
            let task = state.withLock { s -> Task<AgentToolDispatcher, Never> in
                if let existing = s.dispatcherTask { return existing }
                let identity = s.identity ?? MCPClientIdentity(connectionID: id, peerPID: peerPID)
                let created = Task { await make(identity) }
                s.dispatcherTask = created
                return created
            }
            return await task.value
        }
    }

    @discardableResult
    func launch(
        id: MCPRequestID, method: String, useContentLength: Bool,
        operation: @escaping @Sendable (UUID) async -> Void
    ) -> UUID? {
        let token = UUID()
        return state.withLock { s in
            guard s.inFlight[id] == nil else { return nil }
            s.inFlight[id] = InFlight(
                token: token, task: Task.detached { await operation(token) },
                method: method, useContentLength: useContentLength)
            return token
        }
    }

    /// True when this specific request token is still owed a reply (it wasn't cancelled, replaced, or settled by Stop).
    func finish(_ id: MCPRequestID, token: UUID) -> Bool {
        state.withLock { s in
            guard s.inFlight[id]?.token == token else { return false }
            s.inFlight.removeValue(forKey: id)
            return true
        }
    }

    /// `notifications/cancelled`: stops the request's task; it gets no reply.
    func cancel(_ id: MCPRequestID) { state.withLock { $0.inFlight.removeValue(forKey: id) }?.task.cancel() }

    private func drainInFlight() -> [MCPRequestID: InFlight] {
        state.withLock { s in
            defer { s.inFlight.removeAll() }
            return s.inFlight
        }
    }

    /// Cancels every currently running request task without tearing down the persistent socket.
    func cancelAllInFlight() { for (_, entry) in drainInFlight() { entry.task.cancel() } }

    private static let steerInterruptibleMethods: Set<String> = ["tools/call", "resources/read"]

    func inFlightToolTokens() -> Set<UUID> {
        state.withLock { s in
            Set(s.inFlight.values.compactMap { Self.steerInterruptibleMethods.contains($0.method) ? $0.token : nil })
        }
    }

    /// Answers only the matching in-flight tool/resource requests with a live-steer interruption and cancels their
    /// tasks, keeping the socket open and leaving newer or metadata requests untouched.
    func interruptInFlightForSteer(tokens: Set<UUID>) {
        guard !tokens.isEmpty else { return }
        let matched: [(MCPRequestID, InFlight)] = state.withLock { s in
            let ids = s.inFlight.compactMap { id, entry -> MCPRequestID? in
                tokens.contains(entry.token) && Self.steerInterruptibleMethods.contains(entry.method) ? id : nil
            }
            return ids.compactMap { id in s.inFlight.removeValue(forKey: id).map { (id, $0) } }
        }
        for (requestID, entry) in matched {
            entry.task.cancel()
            send(
                OhmMCPProtocol.steeredReply(id: requestID.foundationValue, method: entry.method),
                useContentLength: entry.useContentLength)
        }
    }

    /// Answers every in-flight request with the stop payload, cancels their work, and hangs up.
    func stop() {
        for (requestID, entry) in drainInFlight() {
            entry.task.cancel()
            send(
                OhmMCPProtocol.stoppedReply(id: requestID.foundationValue, method: entry.method),
                useContentLength: entry.useContentLength)
        }
        socket.shutdown()
    }
}

private final class ClientRegistry: Sendable {
    // MARK: - Types

    /// Whom the person stopped, by the process that connects, until they let them go on.
    private enum Stopped {
        case peers(Set<pid_t>)
        case everyone
    }

    private struct State: Sendable {
        var generation: UInt64 = 0
        var sessions: [UUID: ClientSession] = [:]
        var stopped = Stopped.peers([])
    }

    // MARK: - Variables

    private let state = Mutex(State())
    private var allSessions: [ClientSession] { state.withLock { Array($0.sessions.values) } }

    var isEveryoneStopped: Bool { state.withLock { if case .everyone = $0.stopped { true } else { false } } }

    // MARK: - Actions - Registry

    func currentGeneration() -> UInt64 { state.withLock { $0.generation } }

    func register(_ session: ClientSession, expectedGeneration: UInt64) -> Bool {
        state.withLock { s in
            guard s.generation == expectedGeneration else { return false }
            s.sessions[session.id] = session
            return true
        }
    }

    func close(_ session: ClientSession) {
        state.withLock { _ = $0.sessions.removeValue(forKey: session.id) }
        session.socket.close()
    }

    func contains(_ session: ClientSession) -> Bool { state.withLock { $0.sessions[session.id] != nil } }

    /// Shuts live sessions down (a session's descriptor is closed only by `close`, so it can't be recycled under us);
    /// each `serveClient` then drains its in-flight replies and closes its own descriptor.
    func shutdownAllAndAdvanceGeneration() {
        let sessions = state.withLock { s -> [ClientSession] in
            s.generation &+= 1
            return Array(s.sessions.values)
        }
        for session in sessions { session.socket.shutdown() }
    }

    func isStopped(peer: pid_t) -> Bool {
        state.withLock {
            switch $0.stopped {
            case .peers(let peers): peers.contains(peer)
            case .everyone: true
            }
        }
    }

    func cancelAllInFlight() { for session in allSessions { session.cancelAllInFlight() } }

    func inFlightToolTokens() -> Set<UUID> {
        allSessions.reduce(into: Set<UUID>()) { $0.formUnion($1.inFlightToolTokens()) }
    }

    func interruptInFlightForSteer(tokens: Set<UUID>) {
        for session in allSessions { session.interruptInFlightForSteer(tokens: tokens) }
    }

    func stopEveryone() {
        let sessions = state.withLock { s -> [ClientSession] in
            s.stopped = .everyone
            return Array(s.sessions.values)
        }
        for session in sessions { session.stop() }
    }

    func stop(connectionID: UUID) -> Bool {
        let session = state.withLock { s -> ClientSession? in
            guard let session = s.sessions[connectionID] else { return nil }
            if case .peers(let peers) = s.stopped { s.stopped = .peers(peers.union([session.peerPID])) }
            return session
        }
        session?.stop()
        return session != nil
    }

    func resume() { state.withLock { $0.stopped = .peers([]) } }

    func connectedClients() -> [MCPConnectedClient] {
        allSessions.compactMap { session in
            session.identity.map { MCPConnectedClient(identity: $0, connectedAt: session.connectedAt) }
        }.sorted { $0.connectedAt < $1.connectedAt }
    }

    func hasActiveRequests() -> Bool { allSessions.contains { $0.hasInFlightRequests } }
}
