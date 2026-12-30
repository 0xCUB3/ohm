import Darwin
import Foundation
import OhmCore
import OhmMemory
import Synchronization

/// Safe JSON text for tool replies: every reply goes through `JSONSerialization`, never string interpolation.
public enum OhmJSON {
    /// Compact, key-sorted JSON for any `JSONSerialization` object (or fragment); `fallback` when it can't encode.
    public static func string(_ object: Any, fallback: String = "{}") -> String {
        guard JSONSerialization.isValidJSONObject(object) || object is String || object is NSNumber || object is NSNull,
            let data = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
            )
        else {
            return fallback
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// `Encodable` value as a `JSONSerialization` object, so typed results can nest inside dictionary replies.
    public static func object<T: Encodable>(_ value: T) -> Any {
        guard let data = try? JSONEncoder().encode(value),
            let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else {
            return NSNull()
        }
        return object
    }

    /// Pretty-printed, key-sorted JSON for CLI/config output; `fallback` when it can't encode.
    public static func prettyString(_ object: Any, fallback: String = "{}") -> String {
        guard JSONSerialization.isValidJSONObject(object),
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return fallback }
        return String(decoding: data, as: UTF8.self)
    }

    public static func iso8601Encoder(
        prettySorted: Bool = false, withoutEscapingSlashes: Bool = false, fractionalSeconds: Bool = false
    ) -> JSONEncoder {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = []
        if prettySorted { formatting.formUnion([.prettyPrinted, .sortedKeys]) }
        if withoutEscapingSlashes { formatting.insert(.withoutEscapingSlashes) }
        encoder.outputFormatting = formatting
        if fractionalSeconds {
            encoder.dateEncodingStrategy = .custom { date, enc in
                var container = enc.singleValueContainer()
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                try container.encode(formatter.string(from: date))
            }
        } else {
            encoder.dateEncodingStrategy = .iso8601
        }
        return encoder
    }

    public static func iso8601Decoder(fractionalSeconds: Bool = false) -> JSONDecoder {
        let decoder = JSONDecoder()
        if fractionalSeconds {
            decoder.dateDecodingStrategy = .custom { dec in
                let container = try dec.singleValueContainer()
                let string = try container.decode(String.self)
                let withFractional = ISO8601DateFormatter()
                withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                let plain = ISO8601DateFormatter()
                plain.formatOptions = [.withInternetDateTime]
                if let date = withFractional.date(from: string) ?? plain.date(from: string) { return date }
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "Invalid ISO-8601 date string: \(string)")
            }
        } else {
            decoder.dateDecodingStrategy = .iso8601
        }
        return decoder
    }

    static func extractScreenshotImage(
        from object: inout [String: Any]
    ) -> (base64: String, mimeType: String, fileExtension: String)? {
        guard let key = ["base64JPEG", "base64PNG"].first(where: { object[$0] is String }),
            let base64 = object.removeValue(forKey: key) as? String
        else { return nil }
        let isJPEG = key == "base64JPEG"
        let mimeType = (object["mimeType"] as? String) ?? (isJPEG ? "image/jpeg" : "image/png")
        return (base64, mimeType, isJPEG ? "jpg" : "png")
    }

    public static func parseObject(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }
}

/// Who is driving Ohm over one authenticated socket connection.
public struct MCPClientIdentity: Sendable, Equatable, Hashable, Codable {
    /// Unique per socket connection; pass to `OhmUnixMCPServer.disconnectClient(id:)`.
    public let connectionID: UUID
    /// `clientInfo.name` from the MCP `initialize` request, or the detected parent app name.
    public let clientName: String?
    public let clientVersion: String?
    /// PID of the MCP client app (the bridge's parent), as reported by the bridge.
    public let clientPID: Int32?
    /// Kernel-verified PID of the process on the other end of the socket (usually `ohm mcp`).
    public let peerPID: Int32
    /// The chat `ohmd` runs that the connection works for, which has rules of its own about the person's tabs.
    public let chatID: UUID?
    /// The Space the connection works in, or nil for the one on screen.
    public let spaceID: UUID?

    public init(
        connectionID: UUID = UUID(),
        clientName: String? = nil,
        clientVersion: String? = nil,
        clientPID: Int32? = nil,
        peerPID: Int32 = 0,
        chatID: UUID? = nil,
        spaceID: UUID? = nil
    ) {
        self.connectionID = connectionID
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.clientPID = clientPID
        self.peerPID = peerPID
        self.chatID = chatID
        self.spaceID = spaceID
    }

    /// What each `ohm` command calls itself; `ohm mcp` gives the name of the app that runs it.
    static let commandName = "ohm-cli"

    /// Whether this is one `ohm` command, whose connection ends with its answer: the next command is another connection,
    /// so nothing it opens can wait for it.
    public var isOneCommand: Bool { clientName == Self.commandName }

    /// Human name for UI ("Claude Code", "Codex", "Cursor", ...).
    public var displayName: String {
        clientName.map(Self.displayName(forClientName:)) ?? "Another app"
    }

    /// Maps MCP `clientInfo.name` values and process names to the product names people know.
    public static func displayName(forClientName raw: String) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = name.lowercased()
        let known: [(String, String)] = [
            ("claude", "Claude Code"), ("codex", "Codex"), ("cursor", "Cursor"), ("opencode", "OpenCode"),
            ("antigravity", "Antigravity"), ("agy", "Antigravity"), ("gemini", "Gemini CLI"), ("windsurf", "Windsurf"),
            ("zed", "Zed"), ("vscode", "VS Code"), ("visual studio code", "VS Code"), ("ohm", "Ohm CLI"),
        ]
        let match = known.first { key, _ in
            lower == key || lower.hasPrefix(key + "-") || lower.hasPrefix(key + " ")
                || (key.count >= 5 && lower.contains(key))
        }
        if let match {
            return match.1
        }
        return name.isEmpty ? "Another app" : name
    }

    /// Name of the nearest ancestor process that looks like an AI client, else the parent's name.
    /// Walks past shells and Node so `zsh -> node -> claude` still reads as Claude Code.
    public static func detectAncestorClientName(startingAt pid: pid_t = getppid()) -> String? {
        let passThrough: Set<String> = [
            "zsh", "bash", "sh", "fish", "dash", "node", "bun", "env", "login", "sudo", "npx", "uv", "python3",
        ]
        var current = pid
        var firstName: String?
        for _ in 0..<5 where current > 1 {
            guard let name = processName(pid: current) else { break }
            firstName = firstName ?? name
            if !passThrough.contains(name.lowercased()) {
                return name
            }
            guard let parent = parentPID(of: current), parent != current else { break }
            current = parent
        }
        return firstName
    }

    static func processName(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        // `/Applications/Cursor.app/Contents/MacOS/Cursor Helper` -> "Cursor"
        if let appRange = path.range(of: ".app/", options: .backwards) {
            return URL(fileURLWithPath: String(path[..<appRange.lowerBound])).lastPathComponent
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(info.pbi_ppid)
    }
}

public enum MCPClientAuthDecision: Sendable, Equatable {
    case allow
    /// Refuses the connection; `reason` is shown to the agent as the auth error message.
    case deny(reason: String)
}

/// An authenticated connection, for "Claude Code is using Ohm" UI and per-client Stop buttons.
public struct MCPConnectedClient: Sendable, Equatable, Identifiable {
    public var id: UUID { identity.connectionID }
    public let identity: MCPClientIdentity
    public let connectedAt: Date
}

/// MCP protocol pieces shared by `OhmUnixMCPServer` and the `ohm mcp` stdio bridge, so the bridge can answer
/// `initialize`, `tools/list`, and `resources/list` before Ohm is even running.
public enum OhmMCPProtocol {
    public static let latestProtocolVersion = "2025-03-26"
    public static let supportedProtocolVersions: Set<String> = ["2025-03-26", "2024-11-05"]
    public static let serverName = "ohm"
    public static let serverVersion = "1.0.0"

    /// Tells Ohm which pages the person took out of a chat `ohmd` runs, as fingerprints of their addresses.
    static let chatPagesMethod = "ohm_chat_pages"
    static let stoppedByUserKind = "stopped_by_user"
    public static let stoppedByUserMessage =
        "The user stopped this agent's access to Ohm. Don't retry; tell the user and wait for new instructions."
    public static let accessOffMessage =
        "Ohm external agent access is turned off. Open Ohm Settings -> Advanced -> Command Line and turn on 'Use Ohm from the Command Line'."

    public static func negotiateProtocolVersion(_ requested: String?) -> String {
        guard let requested, supportedProtocolVersions.contains(requested) else { return latestProtocolVersion }
        return requested
    }

    public static func initializeResult(params: [String: Any]?, pack: AskPack = .current) -> [String: Any] {
        [
            "protocolVersion": negotiateProtocolVersion(params?["protocolVersion"] as? String),
            "serverInfo": ["name": serverName, "version": serverVersion],
            "capabilities": [
                "tools": ["listChanged": false],
                "resources": ["listChanged": false, "subscribe": false],
            ],
            "instructions": pack[.mcp],
        ]
    }

    private struct CachedToolSchema: @unchecked Sendable {
        let name: String
        let schema: Any
        let annotations: [String: Any]
    }

    private struct CachedToolsList: @unchecked Sendable {
        let descriptions: [String]
        let full: [[String: Any]]
    }

    private static let eagerToolSchemas: [CachedToolSchema] = decodeSchemas(AgentToolCatalog.eagerTools)
    private static let toolsListCache = Mutex<CachedToolsList?>(nil)

    static func toolSchemaDictionary(
        for definition: AgentToolDefinition, descriptionOverride: String? = nil, pack: AskPack = .current
    ) -> [String: Any] {
        let entry = decodeSchemas([definition])[0]
        var tool: [String: Any] = [
            "name": entry.name,
            "description": descriptionOverride ?? pack.description(ofTool: entry.name),
            "inputSchema": entry.schema,
        ]
        if !entry.annotations.isEmpty { tool["annotations"] = entry.annotations }
        return tool
    }

    private static func decodeSchemas(_ definitions: [AgentToolDefinition]) -> [CachedToolSchema] {
        definitions.map { def in
            let schema = (try? JSONSerialization.jsonObject(with: Data(def.inputSchemaJSON.utf8))) ?? ["type": "object"]
            var annotations: [String: Any] = [:]
            if def.isReadOnly {
                annotations["readOnlyHint"] = true
                if def.isDestructive { annotations["destructiveHint"] = true }
                if def.isIdempotent { annotations["idempotentHint"] = true }
            } else {
                // MCP defaults destructiveHint and openWorldHint to true when omitted.
                annotations["destructiveHint"] = def.isDestructive
                annotations["openWorldHint"] = false
                if def.isIdempotent { annotations["idempotentHint"] = true }
            }
            return CachedToolSchema(name: def.name, schema: schema, annotations: annotations)
        }
    }

    /// Only Ask sockets have a chat to delegate from. Filter the shared cache for each caller.
    public static func toolsListResult(
        includeWorkspaceTools: Bool = false,
        excludedTools: Set<String> = [],
        pack: AskPack = .current
    ) -> [String: Any] {
        let schemas = eagerToolSchemas
        let descriptions = schemas.map { pack.description(ofTool: $0.name) }
        let cached = toolsListCache.withLock { cache -> CachedToolsList in
            if let hit = cache, hit.descriptions == descriptions { return hit }
            let full: [[String: Any]] = zip(schemas, descriptions).map { entry, description in
                var tool: [String: Any] = [
                    "name": entry.name,
                    "description": description,
                    "inputSchema": entry.schema,
                ]
                if !entry.annotations.isEmpty { tool["annotations"] = entry.annotations }
                return tool
            }
            let built = CachedToolsList(descriptions: descriptions, full: full)
            cache = built
            return built
        }
        if includeWorkspaceTools && excludedTools.isEmpty { return ["tools": cached.full] }
        let allowed = includeWorkspaceTools ? AgentToolCatalog.askMCPToolNames : AgentToolCatalog.mcpToolNames
        return [
            "tools": cached.full.filter {
                guard let name = $0["name"] as? String else { return false }
                return allowed.contains(name) && !excludedTools.contains(name)
            }
        ]
    }

    public static func resourcesListResult() -> [String: Any] {
        let resources: [[String: Any]] = [
            [
                "uri": "ohm://tabs", "name": "Open tabs", "mimeType": "application/json",
                "description": "Open non-private tabs with Space and split info.",
            ],
            [
                "uri": "ohm://spaces", "name": "Spaces", "mimeType": "application/json",
                "description": "Non-private Spaces and their tab counts.",
            ],
        ]
        return ["resources": resources]
    }

    public static func resourceTemplatesListResult() -> [String: Any] {
        [
            "resourceTemplates": [
                [
                    "uriTemplate": "ohm://tab/{id}/text", "name": "Tab text", "mimeType": "text/markdown",
                    "description": "Clean readable text of a non-private tab (ids from ohm://tabs).",
                ]
            ]
        ]
    }

    /// What a call of `method` gets once the person stopped its agent.
    static func stoppedReply(id: Any, method: String) -> [String: Any] {
        let payload = ["kind": stoppedByUserKind, "message": stoppedByUserMessage]
        return method == "tools/call"
            ? result(id: id, toolTextResult(OhmJSON.string(payload), isError: true))
            : error(id: id, code: -32004, message: stoppedByUserMessage, data: payload)
    }

    /// What an in-flight call gets when the person sends a live follow-up message redirecting the agent.
    static func steeredReply(id: Any, method: String) -> [String: Any] {
        let message =
            "Interrupted because the user sent a follow-up message. This action may already have taken effect; "
            + "check current state before retrying, and address the user's new message first."
        let payload = ["kind": "steered_by_user", "message": message]
        return method == "tools/call"
            ? result(id: id, toolTextResult(OhmJSON.string(payload), isError: true))
            : error(id: id, code: -32004, message: message, data: payload)
    }

    private static let pictureToolNames: Set<String> = ["browser_screenshot", "device", "browser_media"]

    /// `tools/call` result for a dispatched tool. Pictures become a native MCP image block plus a metadata text
    /// block, never base64 stuffed in a string. Set `compact: false` for machine/socket clients that need lossless JSON.
    public static func toolCallResult(_ result: AgentToolResult, compact: Bool = true) -> [String: Any] {
        if !result.isError, pictureToolNames.contains(result.toolName),
            var meta = OhmJSON.parseObject(result.contentJSON),
            let image = OhmJSON.extractScreenshotImage(from: &meta)
        {
            meta["mimeType"] = image.mimeType
            return [
                "content": [
                    ["type": "image", "data": image.base64, "mimeType": image.mimeType],
                    ["type": "text", "text": OhmJSON.string(meta)],
                ],
                "isError": false,
            ]
        }
        let formattedText: String? =
            if result.isError || !compact {
                nil
            } else {
                switch result.toolName {
                case "computer": outline(in: result.contentJSON)
                case "browser_tabs": compactTabs(in: result.contentJSON)
                case "browser_snapshot": framedText(in: result.contentJSON, bodyKey: "tree")
                case "browser_read": framedParagraphs(in: result.contentJSON)
                default: nil
                }
            }
        var reply = toolTextResult(formattedText ?? result.contentJSON, isError: result.isError)
        // The picture itself saves an agent the call that opens its file.
        if result.toolName == "computer", let meta = OhmJSON.parseObject(result.contentJSON),
            let path = meta["path"] as? String, let mimeType = meta["mimeType"] as? String,
            let picture = FileManager.default.contents(atPath: path)
        {
            let image = ["type": "image", "data": picture.base64EncodedString(), "mimeType": mimeType]
            reply["content"] = [image] + (reply["content"] as? [[String: String]] ?? [])
        }
        return reply
    }

    /// An outline as plain lines, which cost an agent far less than the same in JSON, under what else the answer says.
    private static func outline(in json: String) -> String? {
        guard var answer = OhmJSON.parseObject(json), let outline = answer.removeValue(forKey: "outline") as? String
        else { return nil }
        let isChange = (answer.removeValue(forKey: "changesOnly") as? Bool) == true
        if answer["ok"] as? Bool == true { answer["ok"] = nil }
        answer["unchanged"] = nil
        let news = answer.isEmpty ? nil : OhmJSON.string(answer)
        return [news, isChange ? "Changed:" : nil, outline].compactMap(\.self).joined(separator: "\n")
    }

    private static let compactTabsByteBudget = 3_950

    /// Space-grouped compact rows for `browser_tabs` so a 50-tab listing fits well under 4 KB while keeping every ID.
    private static func compactTabs(in json: String) -> String? {
        guard let data = json.data(using: .utf8),
            let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
            !items.isEmpty
        else { return nil }

        struct Group {
            let header: String
            var tabs: [[String: Any]]
        }
        var groups: [Group] = []
        var indexByKey: [String: Int] = [:]
        for item in items {
            let key: String
            let header: String
            if let device = (item["device"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) {
                key = "peer:\(device)"
                header = "# Device: \(device)"
            } else {
                let spaceID = (item["spaceID"] as? String) ?? ""
                let spaceName = (item["spaceName"] as? String) ?? ""
                key = "space:\(spaceID)|\(spaceName)"
                if !spaceName.isEmpty && !spaceID.isEmpty {
                    header = "# Space: \(spaceName) (\(spaceID))"
                } else if !spaceName.isEmpty {
                    header = "# Space: \(spaceName)"
                } else if !spaceID.isEmpty {
                    header = "# Space: (\(spaceID))"
                } else {
                    header = "# Tabs"
                }
            }
            if let idx = indexByKey[key] {
                groups[idx].tabs.append(item)
            } else {
                indexByKey[key] = groups.count
                groups.append(Group(header: header, tabs: [item]))
            }
        }

        func markers(for item: [String: Any]) -> String {
            var m = ""
            if item["isActive"] as? Bool == true { m += "*" }
            if item["isAttached"] as? Bool == true || item["isUsedByDefault"] as? Bool == true
                || item["isAgentTab"] as? Bool == true
            {
                m += "@"
            }
            if item["isPinned"] as? Bool == true { m += "P" }
            if item["isMuted"] as? Bool == true { m += "M" }
            if item["isPlayingAudio"] as? Bool == true { m += "S" }
            if (item["engine"] as? String)?.lowercased() == "compatibility" { m += "C" }
            if let split = item["splitSide"] as? String {
                if split == "leading" { m += "L" } else if split == "trailing" { m += "R" }
            }
            if item["isLive"] as? Bool == false { m += "!" }
            return m
        }

        func clean(_ text: String, maxChars: Int?) -> String {
            let flat = text.replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let maxChars else { return flat }
            guard maxChars > 0 else { return "" }
            guard flat.count > maxChars else { return flat }
            return maxChars == 1 ? "…" : String(flat.prefix(maxChars - 1)) + "…"
        }

        func render(titleLimit: Int?, urlLimit: Int?, stripHTTPS: Bool) -> String {
            var lines: [String] = []
            lines.reserveCapacity(items.count + groups.count)
            for group in groups {
                lines.append(group.header)
                for item in group.tabs {
                    let id = (item["id"] as? String) ?? ""
                    let mark = markers(for: item)
                    let rawTitle =
                        (item["customTitle"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? (item["title"] as? String) ?? ""
                    var rawURL = (item["urlString"] as? String) ?? ""
                    if stripHTTPS, rawURL.hasPrefix("https://") {
                        rawURL.removeFirst("https://".count)
                    }
                    let prefix = mark.isEmpty ? id : "\(id) \(mark)"
                    lines.append(
                        "\(prefix)\t\(clean(rawTitle, maxChars: titleLimit))\t\(clean(rawURL, maxChars: urlLimit))")
                }
            }
            return lines.joined(separator: "\n")
        }

        let full = render(titleLimit: nil, urlLimit: nil, stripHTTPS: false)
        if full.utf8.count <= compactTabsByteBudget { return full }
        let stripped = render(titleLimit: nil, urlLimit: nil, stripHTTPS: true)
        if stripped.utf8.count <= compactTabsByteBudget { return stripped }
        for (titleCap, urlCap) in [(48, 80), (36, 60), (28, 44), (22, 34), (16, 26), (12, 20), (8, 14), (4, 8)] {
            let candidate = render(titleLimit: titleCap, urlLimit: urlCap, stripHTTPS: true)
            if candidate.utf8.count <= compactTabsByteBudget { return candidate }
        }
        return render(titleLimit: 0, urlLimit: 0, stripHTTPS: true)
    }

    /// Plain-text framing (header JSON line + raw body) to avoid JSON `\n`/`\"` escaping bloat.
    private static func framedText(in json: String, bodyKey: String) -> String? {
        guard var answer = OhmJSON.parseObject(json), let body = answer.removeValue(forKey: bodyKey) as? String,
            !body.isEmpty
        else { return nil }
        let header = answer.isEmpty ? "{}" : OhmJSON.string(answer)
        return "\(header)\n\(body)"
    }

    /// Plain-text framing for single-page `browser_read` replies (header JSON line + raw paragraphs).
    /// Falls back to JSON when empty or when any paragraph contains a blank line so restoration stays lossless.
    private static func framedParagraphs(in json: String) -> String? {
        guard var answer = OhmJSON.parseObject(json),
            let paragraphs = answer.removeValue(forKey: "paragraphs") as? [String],
            !paragraphs.isEmpty,
            !paragraphs.contains(where: { $0.contains("\n\n") })
        else { return nil }
        let header = answer.isEmpty ? "{}" : OhmJSON.string(answer)
        return "\(header)\n\(paragraphs.joined(separator: "\n\n"))"
    }

    public static func toolTextResult(_ text: String, isError: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    static func result(id: Any, _ result: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func error(id: Any, code: Int, message: String, data: Any? = nil) -> [String: Any] {
        var err: [String: Any] = ["code": code, "message": message]
        if let data { err["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": err]
    }
}

/// A JSON-RPC request id that can key dictionaries and cross concurrency domains.
enum MCPRequestID: Sendable, Hashable {
    case int(Int)
    case string(String)
    case null

    init(raw: Any?) {
        if let i = raw as? Int {
            self = .int(i)
        } else if let s = raw as? String {
            self = .string(s)
        } else {
            self = .null
        }
    }

    var foundationValue: Any {
        switch self {
        case .int(let i): return i
        case .string(let s): return s
        case .null: return NSNull()
        }
    }
}

/// Serializes whole frames onto one descriptor so concurrent replies never interleave bytes.
final class MCPFrameWriter: Sendable {
    let fd: Int32
    private let lock = Mutex(())

    init(fd: Int32) { self.fd = fd }

    @discardableResult
    func send(_ obj: [String: Any], useContentLength: Bool) -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else {
            return false
        }
        return sendPayload(body, useContentLength: useContentLength)
    }

    @discardableResult
    func sendPayload(_ payload: Data, useContentLength: Bool) -> Bool {
        let frame = MCPJSONRPCFraming.encodeFrame(payload: payload, useContentLength: useContentLength)
        return lock.withLock { _ in OhmMCPStdioBridge.writeAll(fd: fd, data: frame) }
    }
}
