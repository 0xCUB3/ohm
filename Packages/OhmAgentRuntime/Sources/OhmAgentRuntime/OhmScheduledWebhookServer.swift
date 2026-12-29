import CryptoKit
import Foundation
import Network
import OhmCore
import Synchronization

// MARK: - Types

public struct OhmWebhookSchedule: Codable, Equatable, Sendable {
    public struct Signature: Codable, Equatable, Sendable {
        public enum Encoding: String, Codable, Sendable { case hex, base64 }
        public var header: String
        public var encoding: Encoding
        public var prefix: String
        fileprivate let secret: String

        public init(header: String, encoding: Encoding = .hex, prefix: String = "", secret: String) {
            self.header = header
            self.encoding = encoding
            self.prefix = prefix
            self.secret = secret
        }

        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(header, forKey: .header)
            try values.encode(encoding, forKey: .encoding)
            try values.encode(prefix, forKey: .prefix)
            if encoder.userInfo[OhmWebhookSchedule.privateStore] != nil {
                try values.encode(secret, forKey: .secret)
            }
        }

        fileprivate func matches(_ request: OhmScheduledWebhookServer.Request) -> Bool {
            guard let value = request.headers[header.lowercased()], value.hasPrefix(prefix) else { return false }
            let raw = String(value.dropFirst(prefix.count))
            let bytes: Data
            switch encoding {
            case .hex:
                guard raw.utf8.count == 64, raw.allSatisfy(\.isHexDigit) else { return false }
                var hex = raw[...]
                var decoded = Data()
                while !hex.isEmpty {
                    guard let byte = UInt8(hex.prefix(2), radix: 16) else { return false }
                    decoded.append(byte)
                    hex = hex.dropFirst(2)
                }
                bytes = decoded
            case .base64:
                guard let decoded = Data(base64Encoded: raw) else { return false }
                bytes = decoded
            }
            return HMAC<SHA256>.isValidAuthenticationCode(
                bytes, authenticating: request.body, using: SymmetricKey(data: Data(secret.utf8)))
        }
    }

    public struct Filter: Codable, Equatable, Sendable {
        public enum Operation: String, Codable, Sendable {
            case equals, notEquals, startsWith
            case oneOf = "in"
            case exists
        }
        public let path: String
        public let op: Operation
        public let value: String?
        public let values: [String]?

        public init(path: String, op: Operation, value: String? = nil, values: [String]? = nil) {
            self.path = path
            self.op = op
            self.value = value
            self.values = values
        }

        fileprivate func matches(_ event: [String: Any]) -> Bool {
            let fields = OhmWebhookSchedule.fields(path, in: event)
            switch op {
            case .exists: return !fields.isEmpty
            case .equals: return fields.contains { $0 == value }
            case .notEquals: return !fields.isEmpty && !fields.contains { $0 == value }
            case .startsWith: return fields.contains { $0.hasPrefix(value ?? "") }
            case .oneOf: return fields.contains { values?.contains($0) == true }
            }
        }
    }

    public struct Dedupe: Codable, Equatable, Sendable {
        public let replayKey: String?
        public let coalesceKey: String?
        public let coalesceWindowSeconds: Int?

        public init(replayKey: String? = nil, coalesceKey: String? = nil, coalesceWindowSeconds: Int? = nil) {
            self.replayKey = replayKey
            self.coalesceKey = coalesceKey
            self.coalesceWindowSeconds = coalesceWindowSeconds
        }
    }

    // MARK: - Static Variables

    static let privateStore = CodingUserInfoKey(rawValue: "privateScheduleStore")!

    // MARK: - Variables

    private let token: String
    public var signature: Signature?
    public var filters: [Filter]
    public var dedupe: Dedupe?
    public var maxDeliveryAgeMinutes: Int?
    private var seen: [String: Date] = [:]

    // MARK: - Initializers

    public init(
        signature: Signature? = nil, filters: [Filter] = [], dedupe: Dedupe? = nil, maxDeliveryAgeMinutes: Int? = nil
    ) {
        token = SymmetricKey(size: .bits256).withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
        self.signature = signature
        self.filters = filters
        self.dedupe = dedupe
        self.maxDeliveryAgeMinutes = maxDeliveryAgeMinutes
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(signature, forKey: .signature)
        try values.encode(filters, forKey: .filters)
        try values.encodeIfPresent(dedupe, forKey: .dedupe)
        try values.encodeIfPresent(maxDeliveryAgeMinutes, forKey: .maxDeliveryAgeMinutes)
        if encoder.userInfo[Self.privateStore] != nil {
            try values.encode(token, forKey: .token)
            try values.encode(seen, forKey: .seen)
        }
    }

    // MARK: - Actions - Delivery

    func url(base: URL, id: UUID) -> URL {
        base.appending(path: "hooks").appending(path: id.uuidString).appending(path: token)
    }

    func validate() throws {
        let paths = filters.map(\.path) + [dedupe?.replayKey, dedupe?.coalesceKey].compactMap { $0 }
        guard token.count == 64, token.allSatisfy(\.isHexDigit), signature?.secret.isEmpty != true,
            signature?.header.isEmpty != true,
            filters.count <= 16, (10...3600).contains(dedupe?.coalesceWindowSeconds ?? 120),
            (1...1440).contains(maxDeliveryAgeMinutes ?? 1),
            paths.allSatisfy({ ($0.hasPrefix("headers.") || $0.hasPrefix("body.")) && !$0.hasSuffix(".") }),
            filters.allSatisfy({ $0.op == .exists || ($0.op == .oneOf ? $0.values?.isEmpty == false : $0.value != nil) }
            )
        else { throw OhmScheduledTaskError.invalidSchedule("Invalid webhook configuration.") }
    }

    private static func fields(_ path: String, in event: [String: Any]) -> [String] {
        let normalized = path.hasPrefix("headers.") ? path.lowercased() : path
        var matches: [Any] = [event]
        for part in normalized.split(separator: ".") {
            let array = part.hasSuffix("[]")
            let name = String(array ? part.dropLast(2) : part)
            let next = matches.compactMap { ($0 as? [String: Any])?[name] }
            matches = array ? next.flatMap { $0 as? [Any] ?? [] } : next
        }
        return matches.compactMap {
            if $0 is NSNull { return nil }
            return $0 as? String ?? OhmJSON.string($0)
        }
    }

    func reference(for request: OhmScheduledWebhookServer.Request) -> String {
        let secrets = [token, signature?.secret].compactMap { $0 }
        let payload = SecretRedactor.redact(
            String(decoding: request.body.prefix(32768), as: UTF8.self), knownSecrets: secrets)
        return OhmScheduledTaskGate.reference(
            "POST for task \(request.id.uuidString)\n\(payload)", source: "webhook event", tag: "ohm-webhook-event")
    }

    mutating func accept(_ request: OhmScheduledWebhookServer.Request, now: Date) -> OhmScheduledWebhookServer.Response
    {
        guard request.token.utf8.count == 64,
            zip(token.utf8, request.token.utf8).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0
        else { return .forbidden }
        guard signature?.matches(request) != false else { return .unauthorized }
        guard let body = try? JSONSerialization.jsonObject(with: request.body) else { return .badRequest }
        let event: [String: Any] = ["headers": request.headers, "body": body]
        if let age = maxDeliveryAgeMinutes {
            // Only body fields are covered by a webhook signature.
            let timestamp = Self.fields("body.timestamp", in: event).first
            let raw = timestamp ?? (signature == nil ? request.headers["x-webhook-timestamp"] : nil) ?? ""
            guard
                let date = Double(raw).map({ Date(timeIntervalSince1970: $0) })
                    ?? ISO8601DateFormatter().date(from: raw),
                (-60...Double(age * 60)).contains(now.timeIntervalSince(date))
            else { return .forbidden }
        }
        guard filters.allSatisfy({ $0.matches(event) }) else { return .ignored }
        if let dedupe {
            var additions = [String: Date]()
            for (index, path) in [dedupe.replayKey, dedupe.coalesceKey].enumerated() {
                guard let path else { continue }
                guard let value = Self.fields(path, in: event).first, !value.isEmpty else { return .ignored }
                let key = Data(SHA256.hash(data: Data("\(index)/\(path)/\(value)".utf8))).base64EncodedString()
                if let expiry = seen[key], expiry > now { return .ignored }
                let duration = index == 0 ? 86400 : dedupe.coalesceWindowSeconds ?? 120
                additions[key] = now.addingTimeInterval(Double(duration))
            }
            seen = seen.filter { $0.value > now }
            seen.merge(additions) { _, new in new }
            while seen.count > 512, let oldest = seen.min(by: { $0.value < $1.value }) {
                seen.removeValue(forKey: oldest.key)
            }
        }
        return .accepted
    }
}

// MARK: - Loopback server

public final class OhmScheduledWebhookServer: Sendable {
    // MARK: - Types

    struct Request: Sendable {
        let id: UUID
        let token: String
        let headers: [String: String]
        let body: Data

    }

    enum Response: String {
        case accepted = "202 Accepted"
        case ignored = "200 OK"
        case unauthorized = "401 Unauthorized"
        case forbidden = "403 Forbidden"
        case missing = "404 Not Found"
        case tooLarge = "413 Content Too Large"
        case badRequest = "400 Bad Request"
        case unavailable = "503 Service Unavailable"
    }

    // MARK: - Static Variables

    public static let defaultPort: UInt16 = 47891
    private static let maxBody = 256 * 1024
    private static let maxHeader = 16 * 1024

    // MARK: - Variables

    private let listener: NWListener
    private let queue = DispatchQueue(label: "app.ohm.scheduler.webhooks", qos: .utility)
    private let handle: @Sendable (Request) -> Response
    private let connections = Mutex<[ObjectIdentifier: NWConnection]>([:])
    public let port: UInt16
    public var localBaseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    // MARK: - Initializers

    init?(handle: @escaping @Sendable (Request) -> Response) {
        self.handle = handle
        guard let ready = Self.bind(Self.defaultPort, queue: queue) ?? Self.bind(0, queue: queue),
            let port = ready.port?.rawValue
        else { return nil }
        listener = ready
        self.port = port
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            self.receive(connection)
        }
    }

    deinit { stop() }

    // MARK: - Actions - HTTP

    private static func bind(_ port: UInt16, queue: DispatchQueue) -> NWListener? {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        let signal = DispatchSemaphore(value: 0)
        listener.newConnectionHandler = { $0.cancel() }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .waiting: signal.signal()
            default: break
            }
        }
        listener.start(queue: queue)
        guard signal.wait(timeout: .now() + 2) == .success, case .ready = listener.state else {
            listener.cancel()
            return nil
        }
        return listener
    }

    func stop() {
        listener.cancel()
        connections.withLock { active in
            for connection in active.values { connection.cancel() }
            active.removeAll()
        }
    }

    private func receive(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        guard
            connections.withLock({ active in
                guard active.count < 32 else { return false }
                active[key] = connection
                return true
            })
        else {
            connection.cancel()
            return
        }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections.withLock { _ = $0.removeValue(forKey: key) }
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak connection] in connection?.cancel() }
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, done, error in
            guard let self, let data, error == nil else {
                connection.cancel()
                return
            }
            let input = buffer + data
            guard let response = self.parse(input) else {
                if done { connection.cancel() } else { self.read(connection, buffer: input) }
                return
            }
            let reply = "HTTP/1.1 \(response.rawValue)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func parse(_ input: Data) -> Response? {
        guard let boundary = input.range(of: Data("\r\n\r\n".utf8)) else {
            return input.count > Self.maxHeader ? .tooLarge : nil
        }
        guard boundary.lowerBound <= Self.maxHeader else { return .tooLarge }
        let lines = String(decoding: input[..<boundary.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count == 3, request[0] == "POST" else { return .missing }
        let path = request[1].split(separator: "/", omittingEmptySubsequences: false)
        guard path.count == 4, path[0].isEmpty, path[1] == "hooks", let id = UUID(uuidString: String(path[2])) else {
            return .missing
        }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .badRequest }
            let key = line[..<colon].lowercased()
            guard headers[key] == nil else { return .badRequest }
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil, let length = Int(headers["content-length"] ?? ""), length >= 0 else {
            return .badRequest
        }
        guard length <= Self.maxBody else { return .tooLarge }
        let body = input[boundary.upperBound...]
        guard body.count >= length else { return nil }
        guard body.count == length else { return .badRequest }
        return handle(Request(id: id, token: String(path[3]), headers: headers, body: Data(body)))
    }

    // MARK: - Actions - Public routing

    struct FunnelStatus: Decodable {
        struct WebServer: Decodable {
            struct Route: Decodable {
                let proxy: String?
                enum CodingKeys: String, CodingKey { case proxy = "Proxy" }
            }
            let handlers: [String: Route]
            enum CodingKeys: String, CodingKey { case handlers = "Handlers" }
        }
        struct Port: Decodable {}
        let web: [String: WebServer]?
        let allowFunnel: [String: Bool]?
        let tcp: [String: Port]?
        enum CodingKeys: String, CodingKey {
            case web = "Web"
            case allowFunnel = "AllowFunnel"
            case tcp = "TCP"
        }

        func publicURL(for local: URL, onPort: Int? = nil) -> URL? {
            for (address, server) in web ?? [:] where allowFunnel?[address] == true {
                guard let proxy = server.handlers["/"]?.proxy, let target = URL(string: proxy),
                    target.scheme == "http", ["localhost", "127.0.0.1"].contains(target.host),
                    target.port == local.port, target.path.isEmpty || target.path == "/",
                    let base = OhmScheduledWebhookServer.publicBase("https://" + address),
                    onPort == nil || base.port == onPort
                else { continue }
                return base
            }
            return nil
        }
    }

    public static func publicBase(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", let host = url.host, !host.isEmpty,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { return nil }
        return url
    }

    private func funnel(_ arguments: [String]) async throws -> Data {
        let paths = [
            "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        ]
        guard let executable = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let output = await SubprocessLifecycle.runCaptured(
            executable: executable, arguments: ["funnel"] + arguments,
            timeoutSeconds: 5, maxOutputBytes: 65536)
        guard output.exitCode == 0, !output.stdoutTruncated else { throw CocoaError(.executableLoad) }
        return output.stdout
    }

    private func status() async throws -> FunnelStatus {
        try await JSONDecoder().decode(FunnelStatus.self, from: funnel(["status", "--json"]))
    }

    public func detectedFunnel(onPort: Int? = nil) async -> URL? {
        try? await status().publicURL(for: localBaseURL, onPort: onPort)
    }

    public func setFunnel(_ enabled: Bool) async throws {
        let current = try await status()
        let ours = current.publicURL(for: localBaseURL, onPort: 10000) != nil
        guard ours != enabled else { return }
        let routes = (current.web ?? [:]).filter { $0.key.hasSuffix(":10000") }
        guard
            enabled
                ? routes.isEmpty && current.tcp?["10000"] == nil
                : routes.count == 1 && routes.first?.value.handlers.count == 1
        else { throw CocoaError(.fileWriteFileExists) }
        _ = try await funnel(
            enabled ? ["--bg", "--https=10000", localBaseURL.absoluteString] : ["--https=10000", "off"])
    }

    public func publicBaseURL() async -> URL? {
        if let custom = Self.publicBase(UserDefaults.standard.string(forKey: "webhookPublicBaseURL") ?? "") {
            return custom
        }
        return await detectedFunnel()
    }
}
