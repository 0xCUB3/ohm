import Darwin
import Foundation

public enum OhmLiveClientError: Error, Sendable, Equatable, CustomStringConvertible {
    /// Nothing is listening: Ohm is closed or Connect Terminal Tools hasn't been used since it launched.
    case notRunning
    /// Ohm answered but wants the session key that Connect Terminal Tools copies (`--nonce`).
    case needsSessionKey
    case rejectedSessionKey
    case noResponse
    case toolFailed(String)

    public var description: String {
        switch self {
        case .notRunning:
            "Ohm isn't running, or its terminal tools are off. Open Ohm, choose Connect Terminal Tools, then try again."
        case .needsSessionKey:
            "Ohm is running but needs its session key. In Ohm, choose Connect Terminal Tools and run the copied command in front of this one (it includes --nonce)."
        case .rejectedSessionKey:
            "Ohm rejected the session key. It changes each time Ohm restarts; choose Connect Terminal Tools again and use the new command."
        case .noResponse:
            "Ohm stopped responding before it answered."
        case .toolFailed(let message):
            message
        }
    }
}

/// One-shot JSON-RPC client for the running Ohm app's terminal-tools socket (`ohm status`, `tabs`, `open`, `repl`).
public struct OhmLiveClient: Sendable {
    public var socketPath: String
    public var nonce: String?
    public var timeoutSeconds: Int
    /// The socket came from `--socket` or `OHM_MCP_SOCKET` rather than Ohm's default location.
    public var socketIsExplicit: Bool
    /// The persistent `0600` key read at call time when no nonce was given for the default socket, so external
    /// clients need no secret in argv, `ps`, or their config files.
    public var keyFileURL: URL?

    /// Flags win over `OHM_MCP_SOCKET` / `OHM_MCP_NONCE`, which win over the default socket and its key file.
    public init(
        target: OhmLiveTarget = OhmLiveTarget(),
        timeoutSeconds: Int = 150,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let socket = target.socketPath ?? environment["OHM_MCP_SOCKET"].flatMap { $0.isEmpty ? nil : $0 }
        self.socketPath = socket ?? OhmUnixMCPServer.defaultSocketURL.path
        self.socketIsExplicit = socket != nil
        self.nonce = target.nonce ?? environment["OHM_MCP_NONCE"]
        self.timeoutSeconds = timeoutSeconds
        self.keyFileURL = (socket == nil && (nonce ?? "").isEmpty) ? OhmUnixMCPServer.defaultKeyURL : nil
    }

    /// Whether the caller asked for the live app (a socket or session key) instead of local fallbacks.
    public var isTargeted: Bool { socketIsExplicit || !(nonce ?? "").isEmpty }

    /// The explicit nonce, else the key file's key.
    public func resolvedNonce() -> String? {
        if let nonce, !nonce.isEmpty { return nonce }
        return keyFileURL.flatMap { OhmUnixMCPServer.readPersistentKey(at: $0) }
    }

    /// Confirms Ohm is reachable and accepts the session key.
    public func ping() throws {
        _ = try call(method: "ping", params: [:])
    }

    /// Runs one Ohm tool and returns its text content (JSON for most tools; metadata for screenshots).
    public func callTool(_ name: String, arguments: [String: Any] = [:]) throws -> String {
        let result = try call(method: "tools/call", params: ["name": name, "arguments": arguments])
        let text = ((result["content"] as? [[String: Any]])?.first { $0["type"] as? String == "text" }?["text"] as? String) ?? ""
        guard result["isError"] as? Bool == true else { return text }
        throw OhmLiveClientError.toolFailed(Self.toolErrorMessage(text))
    }

    /// A failed tool's bare `{"error": "invalidArguments(\"…\")"}` payload as plain text; structured payloads
    /// (such as a human-takeover pause) are returned unchanged so callers keep every field.
    public static func toolErrorMessage(_ contentJSON: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(contentJSON.utf8)) as? [String: Any],
              object.count == 1, let message = object["error"] as? String else { return contentJSON }
        return plainMessage(message)
    }

    /// Unwraps Swift enum descriptions such as `invalidArguments("Browser bridge unavailable")` to their message.
    /// Cases with labeled fields (`loopBreakerTripped(tool: "x", consecutiveCount: 3)`) keep their name, the only
    /// part that says what went wrong.
    public static func plainMessage(_ raw: String) -> String {
        func payload(_ text: String) -> String? {
            guard let open = text.firstIndex(of: "("), text.hasSuffix(")"),
                  text[..<open].allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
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
            throw OhmLiveClientError.notRunning
        }
        defer { close(fd) }
        SubprocessLifecycle.disableSigpipe(fd: fd)
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        if let nonce = resolvedNonce() {
            let auth = try send(fd: fd, ["jsonrpc": "2.0", "id": 0, "method": "ohm_auth", "params": [
                "nonce": nonce, "clientName": "ohm-cli", "clientPID": Int(getpid())
            ]])
            if let error = auth["error"] as? [String: Any] {
                if error["code"] as? Int == -32001 { throw OhmLiveClientError.rejectedSessionKey }
                throw OhmLiveClientError.toolFailed((error["message"] as? String) ?? "Ohm refused the connection.")
            }
        }
        let response = try send(fd: fd, ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        if let error = response["error"] as? [String: Any] {
            if error["code"] as? Int == -32001 { throw OhmLiveClientError.needsSessionKey }
            throw OhmLiveClientError.toolFailed((error["message"] as? String) ?? "Ohm returned an error.")
        }
        return (response["result"] as? [String: Any]) ?? [:]
    }

    private func send(fd: Int32, _ payload: [String: Any]) throws -> [String: Any] {
        var data = try JSONSerialization.data(withJSONObject: payload)
        data.append(0x0A)
        guard OhmMCPStdioBridge.writeAll(fd: fd, data: data),
              let line = OhmMCPStdioBridge.readLineFromFD(fd), !line.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw OhmLiveClientError.noResponse
        }
        return object
    }
}
