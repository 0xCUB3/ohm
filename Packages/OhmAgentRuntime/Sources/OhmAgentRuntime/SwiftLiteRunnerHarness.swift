import Foundation

public enum LiteProviderKind: String, Sendable, Codable, Hashable, CaseIterable {
    case openAIResponses
    case openAIChatCompletions
    case anthropicMessages
    case gemini
    case ollama
    case openAICompatibleProxy
}

public struct LiteEndpointConfig: Sendable, Codable, Equatable {
    public let provider: LiteProviderKind
    public let baseURL: URL
    public let model: String
    public let apiKey: String?
    public let maxTurns: Int

    public init(
        provider: LiteProviderKind,
        baseURL: URL,
        model: String,
        apiKey: String? = nil,
        maxTurns: Int = 10
    ) {
        self.provider = provider
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.maxTurns = max(1, maxTurns)
    }

    public var isLocalLoopbackOllama: Bool {
        guard provider == .ollama else { return false }
        let host = (baseURL.host ?? "").lowercased()
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }
}

public struct LiteHTTPResponse: Sendable {
    public let statusCode: Int
    /// Response headers with lowercased names.
    public let headers: [String: String]
    public let lines: AsyncThrowingStream<String, Error>

    public init(statusCode: Int, headers: [String: String] = [:], lines: AsyncThrowingStream<String, Error>) {
        self.statusCode = statusCode
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }) { first, _ in first }
        self.lines = lines
    }
}

public protocol LiteHTTPTransport: Sendable {
    func stream(_ request: URLRequest) async throws -> LiteHTTPResponse
}

public final class EphemeralURLSessionTransport: LiteHTTPTransport, @unchecked Sendable {
    /// Process-wide default: every SwiftLite turn and harness instance shares one session, so follow-up requests
    /// reuse its warm TLS / HTTP-2 connections instead of handshaking again. Ephemeral config: no disk cache or cookies.
    public static let shared = EphemeralURLSessionTransport()

    private let session: URLSession

    public convenience init() {
        self.init(configuration: .ephemeral)
    }

    init(configuration config: URLSessionConfiguration) {
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func stream(_ request: URLRequest) async throws -> LiteHTTPResponse {
        let (bytes, response) = try await session.bytes(for: request)
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for case let (name as String, value as String) in http?.allHeaderFields ?? [:] { headers[name] = value }
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    // SSE and NDJSON frames end at `\n` only (the parser trims a trailing `\r`). `bytes.lines` also
                    // breaks on U+0085, U+2028 and U+2029, which JSON strings may carry unescaped, so a delta holding
                    // one would split into two unparseable halves and be dropped. It also swallows SSE's blank lines.
                    var line: [UInt8] = []
                    for try await byte in bytes {
                        guard byte == 0x0A else { line.append(byte); continue }
                        continuation.yield(String(decoding: line, as: UTF8.self))
                        line.removeAll(keepingCapacity: true)
                    }
                    if !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
        return LiteHTTPResponse(statusCode: http?.statusCode ?? 200, headers: headers, lines: stream)
    }
}

/// Bounded retry for transient provider failures (HTTP 429/5xx/529, an in-stream overloaded or rate-limit error,
/// a dropped connection) that strike before the request has streamed any text, so nothing is ever emitted twice.
public struct LiteRetryPolicy: Sendable, Equatable {
    public var maxRetries: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval

    public static let standard = LiteRetryPolicy(maxRetries: 2, baseDelay: 0.5, maxDelay: 5)

    public init(maxRetries: Int, baseDelay: TimeInterval, maxDelay: TimeInterval) {
        self.maxRetries = max(0, maxRetries)
        self.baseDelay = max(0, baseDelay)
        self.maxDelay = max(0, maxDelay)
    }

    static let retryableStatuses: Set<Int> = [429, 500, 502, 503, 504, 529]
    static let retryableErrorKinds: Set<String> = [
        "overloaded_error", "rate_limit_error", "api_error", "server_error", "rate_limit_exceeded", "UNAVAILABLE"
    ]

    /// Wait before retry `attempt` (0-based): the server's `Retry-After` when given, else jittered exponential
    /// backoff; capped at `maxDelay` either way.
    func delay(attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        let backoff = baseDelay * pow(2, Double(attempt)) * Double.random(in: 0.5...1)
        return min(maxDelay, max(0, retryAfter ?? backoff))
    }

    /// `Retry-After` in seconds (OpenAI's `retry-after-ms` first). HTTP-date values fall back to backoff.
    static func retryAfter(_ headers: [String: String]) -> TimeInterval? {
        if let ms = headers["retry-after-ms"].flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }) { return ms / 1000 }
        return headers["retry-after"].flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }
}

/// Transport D: Pure Swift `URLSession` ephemeral streaming SSE/NDJSON runner
/// with multi-turn tool-call loop and strict `keepOnThisMac` enforcement.
///
/// Warm follow-ups: a completed turn with `persistSession` is kept in memory under its `sessionID`, and a later
/// request whose `resumeSessionID` names it continues that conversation. Nothing touches disk, Private Space
/// requests never store or resume (`HarnessRequest` clamps both), and `stop()` forgets every kept conversation.
public actor SwiftLiteRunnerHarness: HarnessTransport {
    public nonisolated let kind: HarnessKind = .swiftLite

    /// Least-recently-used conversations past this count are evicted.
    static let maxConversations = 8
    /// A kept conversation drops its oldest exchanges once its wire JSON exceeds this many bytes.
    static let maxConversationBytes = 512 * 1024

    private let config: LiteEndpointConfig
    private let dispatcher: AgentToolDispatcher
    private let transport: any LiteHTTPTransport
    private let retryPolicy: LiteRetryPolicy
    private var activeTask: Task<Void, Never>?
    /// Completed exchanges (each a JSON array of wire messages, oldest first) keyed by `HarnessRequest.sessionID`.
    private var conversations: [String: [Data]] = [:]
    private var conversationLRU: [String] = []

    var keptConversationIDs: Set<String> { Set(conversations.keys) }

    public init(
        config: LiteEndpointConfig,
        dispatcher: AgentToolDispatcher,
        transport: any LiteHTTPTransport = EphemeralURLSessionTransport.shared,
        retryPolicy: LiteRetryPolicy = .standard
    ) {
        self.config = config
        self.dispatcher = dispatcher
        self.transport = transport
        self.retryPolicy = retryPolicy
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        activeTask?.cancel()
        let config = self.config
        let dispatcher = self.dispatcher
        let transport = self.transport
        let retryPolicy = self.retryPolicy
        let history = request.resumeSessionID.flatMap { conversations[$0] } ?? []

        return AsyncStream { continuation in
            let task = Task.detached { [weak self] in
                if request.policyContext.keepOnThisMac && !config.isLocalLoopbackOllama {
                    continuation.yield(.failed(
                        message: "Blocked by 'Keep on this Mac': only loopback Ollama is permitted (refused \(config.provider.rawValue))."
                    ))
                    continuation.finish()
                    return
                }

                let exchange = await Self.runConversation(
                    config: config,
                    request: request,
                    history: history,
                    dispatcher: dispatcher,
                    transport: transport,
                    retryPolicy: retryPolicy,
                    continuation: continuation
                )
                if let exchange, request.persistSession {
                    await self?.remember(exchange, after: history, sessionKey: request.sessionID.uuidString)
                }
                continuation.finish()
            }
            self.activeTask = task
        }
    }

    /// Cancels the running turn and forgets every kept conversation (Stop, Kill Switch, New Chat, eviction).
    public func stop() async {
        activeTask?.cancel()
        activeTask = nil
        conversations.removeAll()
        conversationLRU.removeAll()
    }

    private func remember(_ exchange: Data, after history: [Data], sessionKey: String) {
        // Runs on the turn's own task: a turn cancelled by stop() or a newer start() never writes back.
        guard !Task.isCancelled else { return }
        var exchanges = history + [exchange]
        var bytes = exchanges.reduce(0) { $0 + $1.count }
        while bytes > Self.maxConversationBytes, !exchanges.isEmpty {
            bytes -= exchanges.removeFirst().count
        }
        conversationLRU.removeAll { $0 == sessionKey }
        conversations[sessionKey] = exchanges.isEmpty ? nil : exchanges
        guard !exchanges.isEmpty else { return }
        conversationLRU.append(sessionKey)
        while conversationLRU.count > Self.maxConversations {
            conversations[conversationLRU.removeFirst()] = nil
        }
    }

    // MARK: - Conversation Loop

    private struct PendingToolCall {
        var id: String
        var name: String
        var arguments: String
    }

    /// Runs one Ask turn. Returns this exchange's wire messages (prompt through final answer) as JSON when the model
    /// finished with a text answer, so the caller can keep it for a warm follow-up; `nil` otherwise.
    private static func runConversation(
        config: LiteEndpointConfig,
        request: HarnessRequest,
        history: [Data],
        dispatcher: AgentToolDispatcher,
        transport: any LiteHTTPTransport,
        retryPolicy: LiteRetryPolicy,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async -> Data? {
        var messages: [[String: Any]] = []
        if let systemPrompt = request.systemPrompt, !systemPrompt.isEmpty {
            messages.append(["role": "system", "content": systemPrompt])
        }
        for exchange in history {
            messages += (try? JSONSerialization.jsonObject(with: exchange)) as? [[String: Any]] ?? []
        }
        let exchangeStart = messages.count
        messages.append(["role": "user", "content": request.prompt])

        // The answer is the last model turn's text; narration beside tool calls is not part of it.
        var turnText = ""
        var totalInTokens = 0
        var totalOutTokens = 0

        for _ in 0..<config.maxTurns {
            if Task.isCancelled { return nil }

            let urlRequest: URLRequest
            do {
                urlRequest = try buildURLRequest(config: config, request: request, messages: messages)
            } catch {
                continuation.yield(.failed(message: "Failed to build request: \(error)"))
                return nil
            }

            // Retry transient failures (429/5xx/529, overloaded, dropped connection) only while this request has
            // streamed no text, so the user never sees a delta twice.
            var retries = 0
            var attempt: Attempt
            while true {
                attempt = await streamAttempt(
                    config: config, urlRequest: urlRequest, transport: transport, continuation: continuation
                )
                guard case .failed(_, retryable: true, let retryAfter) = attempt, retries < retryPolicy.maxRetries else { break }
                do {
                    try await Task.sleep(for: .seconds(retryPolicy.delay(attempt: retries, retryAfter: retryAfter)))
                } catch {
                    return nil
                }
                retries += 1
            }

            let toolCallsByIndex: [Int: PendingToolCall]
            switch attempt {
            case .cancelled:
                return nil
            case .failed(let message, _, _):
                let suffix = retries > 0 ? " (after \(retries) \(retries == 1 ? "retry" : "retries"))" : ""
                continuation.yield(.failed(message: redacting(config.apiKey, in: message + suffix)))
                return nil
            case .streamed(let text, let calls, let inTokens, let outTokens):
                (turnText, toolCallsByIndex) = (text, calls)
                totalInTokens += inTokens
                totalOutTokens += outTokens
            }

            let orderedCalls = toolCallsByIndex.keys.sorted().compactMap { toolCallsByIndex[$0] }
            if orderedCalls.isEmpty {
                if totalInTokens > 0 || totalOutTokens > 0 {
                    continuation.yield(.usage(inputTokens: totalInTokens, outputTokens: totalOutTokens, costMicros: 0))
                }
                continuation.yield(.completed(finalText: turnText))
                guard !turnText.isEmpty else { return nil }
                messages.append(["role": "assistant", "content": turnText])
                return try? JSONSerialization.data(withJSONObject: Array(messages[exchangeStart...]), options: [.sortedKeys])
            }

            // Execute each call through AgentToolDispatcher, then record the assistant turn and its results.
            let canParallelize = orderedCalls.count > 1 && orderedCalls.allSatisfy { parallelSafeToolNames.contains($0.name) }
            let toolCalls = orderedCalls.map {
                AgentToolCall(id: $0.id, name: $0.name, argumentsJSON: $0.arguments.isEmpty ? "{}" : $0.arguments)
            }

            var results: [AgentToolResult] = []
            if canParallelize {
                for call in toolCalls {
                    continuation.yield(.toolCallStarted(name: call.name, callID: call.id))
                }
                results = await toolCalls.concurrentMap { call in
                    await dispatcher.dispatch(call, context: request.policyContext)
                }
                for (call, result) in zip(toolCalls, results) {
                    continuation.yield(.toolCallFinished(name: call.name, callID: call.id, isError: result.isError))
                }
            } else {
                for call in toolCalls {
                    continuation.yield(.toolCallStarted(name: call.name, callID: call.id))
                    let result = await dispatcher.dispatch(call, context: request.policyContext)
                    continuation.yield(.toolCallFinished(name: call.name, callID: call.id, isError: result.isError))
                    results.append(result)
                }
            }
            messages.append(contentsOf: toolTurnMessages(
                provider: config.provider,
                text: turnText,
                calls: toolCalls,
                results: results
            ))
        }

        continuation.yield(.completed(finalText: turnText))
        return nil
    }

    private enum Attempt {
        case streamed(text: String, calls: [Int: PendingToolCall], inTokens: Int, outTokens: Int)
        case failed(String, retryable: Bool, retryAfter: TimeInterval?)
        case cancelled
    }

    /// One HTTP request: opens the stream, rejects a non-2xx status or an in-stream provider error, and parses
    /// every SSE / NDJSON frame. A failure is retryable only while no text has been emitted.
    private static func streamAttempt(
        config: LiteEndpointConfig,
        urlRequest: URLRequest,
        transport: any LiteHTTPTransport,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async -> Attempt {
        let response: LiteHTTPResponse
        do {
            response = try await transport.stream(urlRequest)
        } catch {
            if isCancellation(error) { return .cancelled }
            return .failed("HTTP error: \(error.localizedDescription)", retryable: isTransient(error), retryAfter: nil)
        }

        guard (200..<300).contains(response.statusCode) else {
            var body = ""
            do {
                for try await line in response.lines {
                    body += body.isEmpty ? line : "\n\(line)"
                    if body.utf8.count > 4096 { break }
                }
            } catch {}
            let detail = errorBodyDetail(body)
            return .failed(
                "HTTP \(response.statusCode)\(detail.isEmpty ? "" : ": \(detail)")",
                retryable: LiteRetryPolicy.retryableStatuses.contains(response.statusCode),
                retryAfter: LiteRetryPolicy.retryAfter(response.headers)
            )
        }

        var turnText = ""
        var toolCallsByIndex: [Int: PendingToolCall] = [:]
        var anthropicCurrentIndex: Int?
        var currentEventName: String?
        var inTokens = 0
        var outTokens = 0
        do {
            for try await rawLine in response.lines {
                if Task.isCancelled { return .cancelled }
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    currentEventName = nil
                    continue
                }
                if trimmed.hasPrefix("event:") {
                    currentEventName = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    continue
                }
                var jsonText = Substring(trimmed)
                if jsonText.hasPrefix("data:") {
                    jsonText = jsonText.dropFirst(5).drop(while: \.isWhitespace)
                    if jsonText == "[DONE]" { break }
                }
                guard let obj = (try? JSONSerialization.jsonObject(with: Data(jsonText.utf8))) as? [String: Any] else {
                    continue
                }
                if let error = providerError(obj) {
                    let retryable = turnText.isEmpty && LiteRetryPolicy.retryableErrorKinds.contains(error.kind ?? "")
                    return .failed("\(config.provider.rawValue) stream error: \(error.detail)", retryable: retryable, retryAfter: nil)
                }
                parseStreamObject(
                    obj,
                    provider: config.provider,
                    eventName: currentEventName,
                    turnText: &turnText,
                    toolCallsByIndex: &toolCallsByIndex,
                    anthropicCurrentIndex: &anthropicCurrentIndex,
                    totalInTokens: &inTokens,
                    totalOutTokens: &outTokens,
                    continuation: continuation
                )
            }
        } catch {
            if Task.isCancelled || isCancellation(error) { return .cancelled }
            return .failed(
                "Stream interrupted: \(error.localizedDescription)",
                retryable: turnText.isEmpty && isTransient(error),
                retryAfter: nil
            )
        }
        return .streamed(text: turnText, calls: toolCallsByIndex, inTokens: inTokens, outTokens: outTokens)
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func isTransient(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.networkConnectionLost, .timedOut, .cannotConnectToHost].contains(code)
    }

    /// The provider's error kind and message from an error body or stream frame: Anthropic and OpenAI
    /// `{"error":{"type"|"code","message"}}`, Anthropic `{"type":"error",…}`, Responses `error` / `response.failed`,
    /// Gemini `{"error":{"status","message"}}`, Ollama `{"error":"…"}`.
    static func providerError(_ obj: [String: Any]) -> (kind: String?, detail: String)? {
        if let text = obj["error"] as? String { return (nil, text) }
        let type = obj["type"] as? String
        let error = (obj["error"] as? [String: Any])
            ?? (type == "response.failed" ? (obj["response"] as? [String: Any])?["error"] as? [String: Any] : nil)
            ?? (type == "error" ? obj : nil)
        guard let error else { return nil }
        let kind = (error["code"] as? String) ?? (error["type"] as? String) ?? (error["status"] as? String)
        let message = (error["message"] as? String) ?? ""
        let detail = [kind, message].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ": ")
        return (kind, detail.isEmpty ? "unknown error" : detail)
    }

    /// `kind: message` from a non-2xx body (plain or SSE-framed JSON), else its first 512 characters.
    static func errorBodyDetail(_ body: String) -> String {
        let candidates = [body] + body.split(separator: "\n").map {
            $0.hasPrefix("data:") ? String($0.dropFirst(5)) : String($0)
        }
        for candidate in candidates {
            if let obj = (try? JSONSerialization.jsonObject(with: Data(candidate.utf8))) as? [String: Any],
               let error = providerError(obj) {
                return error.detail
            }
        }
        return String(body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(512))
    }

    /// Provider errors may echo request headers; never surface the configured key.
    private static func redacting(_ apiKey: String?, in message: String) -> String {
        guard let apiKey, apiKey.count >= 8 else { return message }
        return message.replacingOccurrences(of: apiKey, with: "[redacted]")
    }

    private static let parallelSafeToolNames = Set(AgentToolCatalog.allTools.filter(\.isReadOnly).map(\.name) + ["browser_open"])

    /// The assistant tool-call turn plus its results, in the provider's wire format. Anthropic needs one
    /// assistant message of `tool_use` blocks followed by one user message holding every `tool_result`.
    static func toolTurnMessages(
        provider: LiteProviderKind,
        text: String,
        calls: [AgentToolCall],
        results: [AgentToolResult]
    ) -> [[String: Any]] {
        guard provider == .anthropicMessages else {
            let assistant: [String: Any] = [
                "role": "assistant",
                "content": text,
                "tool_calls": calls.map { call in
                    ["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.argumentsJSON]]
                }
            ]
            return [assistant] + zip(calls, results).map { call, result in
                ["role": "tool", "tool_call_id": call.id, "name": call.name, "content": result.contentJSON]
            }
        }
        var assistantBlocks: [[String: Any]] = text.isEmpty ? [] : [["type": "text", "text": text]]
        for call in calls {
            let input = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any]
            assistantBlocks.append(["type": "tool_use", "id": call.id, "name": call.name, "input": input ?? [:]])
        }
        let resultBlocks: [[String: Any]] = zip(calls, results).map { call, result in
            var block: [String: Any] = ["type": "tool_result", "tool_use_id": call.id, "content": result.contentJSON]
            if result.isError { block["is_error"] = true }
            return block
        }
        return [["role": "assistant", "content": assistantBlocks], ["role": "user", "content": resultBlocks]]
    }

    private static func parseStreamObject(
        _ obj: [String: Any],
        provider: LiteProviderKind,
        eventName: String?,
        turnText: inout String,
        toolCallsByIndex: inout [Int: PendingToolCall],
        anthropicCurrentIndex: inout Int?,
        totalInTokens: inout Int,
        totalOutTokens: inout Int,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) {
        switch provider {
        case .openAIChatCompletions, .openAICompatibleProxy:
            if let choices = obj["choices"] as? [[String: Any]], let first = choices.first,
               let delta = first["delta"] as? [String: Any] {
                if let content = delta["content"] as? String, !content.isEmpty {
                    turnText.append(content)
                    continuation.yield(.textDelta(content))
                }
                if let tcArray = delta["tool_calls"] as? [[String: Any]] {
                    for tc in tcArray {
                        let idx = (tc["index"] as? Int) ?? 0
                        var entry = toolCallsByIndex[idx] ?? PendingToolCall(
                            id: (tc["id"] as? String) ?? "call_\(idx)",
                            name: "",
                            arguments: ""
                        )
                        if let id = tc["id"] as? String, !id.isEmpty { entry.id = id }
                        if let fn = tc["function"] as? [String: Any] {
                            // OpenAI sends the name once; some compatible proxies repeat it on every chunk.
                            if let name = fn["name"] as? String, name != entry.name { entry.name.append(name) }
                            if let args = fn["arguments"] as? String { entry.arguments.append(args) }
                        }
                        toolCallsByIndex[idx] = entry
                    }
                }
            }
            if let usage = obj["usage"] as? [String: Any] {
                // `prompt_tokens` already includes `prompt_tokens_details.cached_tokens`.
                totalInTokens += (usage["prompt_tokens"] as? Int) ?? 0
                totalOutTokens += (usage["completion_tokens"] as? Int) ?? 0
            }

        case .openAIResponses:
            let type = (obj["type"] as? String) ?? eventName ?? ""
            if type == "response.output_text.delta", let delta = obj["delta"] as? String, !delta.isEmpty {
                turnText.append(delta)
                continuation.yield(.textDelta(delta))
            } else if type == "response.output_item.added", let item = obj["item"] as? [String: Any],
                      (item["type"] as? String) == "function_call" {
                let idx = (obj["output_index"] as? Int) ?? toolCallsByIndex.count
                let id = (item["call_id"] as? String) ?? (item["id"] as? String) ?? "resp_call_\(idx)"
                let name = (item["name"] as? String) ?? ""
                let args = (item["arguments"] as? String) ?? ""
                toolCallsByIndex[idx] = PendingToolCall(id: id, name: name, arguments: args)
            } else if type == "response.output_item.done", let item = obj["item"] as? [String: Any],
                      (item["type"] as? String) == "function_call", let idx = obj["output_index"] as? Int,
                      let args = item["arguments"] as? String, !args.isEmpty {
                // The finished item holds the complete arguments, whatever deltas were missed.
                toolCallsByIndex[idx]?.arguments = args
            } else if type == "response.function_call_arguments.delta", let delta = obj["delta"] as? String {
                let idx = (obj["output_index"] as? Int) ?? max(0, toolCallsByIndex.count - 1)
                if var entry = toolCallsByIndex[idx] {
                    entry.arguments.append(delta)
                    toolCallsByIndex[idx] = entry
                }
            } else if type == "response.completed", let usage = (obj["response"] as? [String: Any])?["usage"] as? [String: Any] {
                // `input_tokens` already includes `input_tokens_details.cached_tokens`.
                totalInTokens += (usage["input_tokens"] as? Int) ?? 0
                totalOutTokens += (usage["output_tokens"] as? Int) ?? 0
            }

        case .anthropicMessages:
            let type = (obj["type"] as? String) ?? eventName ?? ""
            if type == "content_block_start", let idx = obj["index"] as? Int,
               let block = obj["content_block"] as? [String: Any],
               (block["type"] as? String) == "tool_use" {
                anthropicCurrentIndex = idx
                toolCallsByIndex[idx] = PendingToolCall(
                    id: (block["id"] as? String) ?? "toolu_\(idx)",
                    name: (block["name"] as? String) ?? "",
                    arguments: ""
                )
            } else if type == "content_block_delta", let delta = obj["delta"] as? [String: Any] {
                let deltaType = delta["type"] as? String
                if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
                    turnText.append(text)
                    continuation.yield(.textDelta(text))
                } else if deltaType == "input_json_delta", let partial = delta["partial_json"] as? String {
                    let idx = (obj["index"] as? Int) ?? anthropicCurrentIndex ?? 0
                    if var entry = toolCallsByIndex[idx] {
                        entry.arguments.append(partial)
                        toolCallsByIndex[idx] = entry
                    }
                }
            } else if type == "message_delta", let usage = obj["usage"] as? [String: Any] {
                totalOutTokens += (usage["output_tokens"] as? Int) ?? 0
            } else if type == "message_start", let message = obj["message"] as? [String: Any],
                      let usage = message["usage"] as? [String: Any] {
                totalInTokens += anthropicPromptTokens(usage)
            }

        case .gemini:
            if let candidates = obj["candidates"] as? [[String: Any]], let first = candidates.first,
               let content = first["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                for part in parts {
                    if let text = part["text"] as? String, !text.isEmpty {
                        turnText.append(text)
                        continuation.yield(.textDelta(text))
                    }
                    if let fn = part["functionCall"] as? [String: Any],
                       let name = fn["name"] as? String {
                        let argsObj = fn["args"] ?? [:]
                        let argsJSON = (try? JSONSerialization.data(withJSONObject: argsObj)).flatMap {
                            String(data: $0, encoding: .utf8)
                        } ?? "{}"
                        let idx = toolCallsByIndex.count
                        toolCallsByIndex[idx] = PendingToolCall(id: "gem_\(idx)", name: name, arguments: argsJSON)
                    }
                }
            }

        case .ollama:
            if let message = obj["message"] as? [String: Any] {
                if let content = message["content"] as? String, !content.isEmpty {
                    turnText.append(content)
                    continuation.yield(.textDelta(content))
                }
                if let tcArray = message["tool_calls"] as? [[String: Any]] {
                    for tc in tcArray {
                        if let fn = tc["function"] as? [String: Any],
                           let name = fn["name"] as? String {
                            let argsObj = fn["arguments"] ?? [:]
                            let argsJSON: String
                            if let str = argsObj as? String {
                                argsJSON = str
                            } else {
                                argsJSON = (try? JSONSerialization.data(withJSONObject: argsObj)).flatMap {
                                    String(data: $0, encoding: .utf8)
                                } ?? "{}"
                            }
                            let idx = toolCallsByIndex.count
                            toolCallsByIndex[idx] = PendingToolCall(id: "ollama_\(idx)", name: name, arguments: argsJSON)
                        }
                    }
                }
            }
            if let evalCount = obj["eval_count"] as? Int {
                totalOutTokens += evalCount
            }
            if let promptEvalCount = obj["prompt_eval_count"] as? Int {
                totalInTokens += promptEvalCount
            }
        }
    }

    /// Anthropic bills every prompt token, cached or not: uncached `input_tokens` plus cache writes and reads.
    static func anthropicPromptTokens(_ usage: [String: Any]?) -> Int {
        ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + ((usage?[$1] as? Int) ?? 0) }
    }

    /// The tool catalog is static, so its schemas are parsed once rather than on every request. Immutable after init.
    nonisolated(unsafe) private static let toolDefinitions: [(name: String, description: String, schema: Any)] =
        AgentToolCatalog.allTools.map { tool in
            let schema = (try? JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8))) ?? ["type": "object"]
            return (tool.name, tool.description, schema)
        }

    private static let ephemeralCache = ["type": "ephemeral"]

    /// Anthropic prompt caching, at most three of the four allowed breakpoints: the last tool (caches the catalog),
    /// the system block (tools + system), and the last block of the newest message, which rolls forward each request
    /// so the whole prior conversation is read back from cache. Breakpoints are added only to the outgoing body and
    /// never stored in `messages`, so earlier turns' markers can't pile up.
    static func anthropicCachedBody(system: String?, messages: [[String: Any]]) -> (system: [[String: Any]]?, tools: [[String: Any]], messages: [[String: Any]]) {
        var tools: [[String: Any]] = toolDefinitions.map { ["name": $0.name, "description": $0.description, "input_schema": $0.schema] }
        if !tools.isEmpty { tools[tools.count - 1]["cache_control"] = ephemeralCache }
        let systemBlocks = system.flatMap { $0.isEmpty ? nil : [["type": "text", "text": $0, "cache_control": ephemeralCache]] }
        var messages = messages
        if var last = messages.popLast() {
            if let text = last["content"] as? String {
                last["content"] = [["type": "text", "text": text, "cache_control": ephemeralCache]]
            } else if var blocks = last["content"] as? [[String: Any]], !blocks.isEmpty {
                blocks[blocks.count - 1]["cache_control"] = ephemeralCache
                last["content"] = blocks
            }
            messages.append(last)
        }
        return (systemBlocks, tools, messages)
    }

    private static func buildURLRequest(
        config: LiteEndpointConfig,
        request: HarnessRequest,
        messages: [[String: Any]]
    ) throws -> URLRequest {
        let model = request.model ?? config.model
        let toolDefs: [[String: Any]] = toolDefinitions.map { tool in
            ["type": "function", "function": ["name": tool.name, "description": tool.description, "parameters": tool.schema]]
        }

        let endpointURL: URL
        var urlRequest: URLRequest
        let bodyDict: [String: Any]

        switch config.provider {
        case .openAIChatCompletions, .openAICompatibleProxy:
            endpointURL = config.baseURL.appendingPathComponent("v1/chat/completions")
            urlRequest = URLRequest(url: endpointURL)
            if let apiKey = config.apiKey {
                urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            var body: [String: Any] = [
                "model": model,
                "stream": true,
                "messages": messages,
                "tools": toolDefs
            ]
            // Streaming chat completions report usage (including cached prompt tokens) only when asked.
            if config.provider == .openAIChatCompletions { body["stream_options"] = ["include_usage": true] }
            bodyDict = body

        case .openAIResponses:
            endpointURL = config.baseURL.appendingPathComponent("v1/responses")
            urlRequest = URLRequest(url: endpointURL)
            if let apiKey = config.apiKey {
                urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            bodyDict = [
                "model": model,
                "stream": true,
                "input": messages
            ]

        case .anthropicMessages:
            endpointURL = config.baseURL.appendingPathComponent("v1/messages")
            urlRequest = URLRequest(url: endpointURL)
            if let apiKey = config.apiKey {
                urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
            urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let cached = anthropicCachedBody(
                system: request.systemPrompt,
                messages: messages.filter { ($0["role"] as? String) != "system" }
            )
            var body: [String: Any] = [
                "model": model,
                "max_tokens": 4096,
                "stream": true,
                "messages": cached.messages,
                "tools": cached.tools
            ]
            if let system = cached.system { body["system"] = system }
            bodyDict = body

        case .gemini:
            endpointURL = config.baseURL.appendingPathComponent("v1beta/models/\(model):streamGenerateContent")
            urlRequest = URLRequest(url: endpointURL)
            if let apiKey = config.apiKey {
                urlRequest.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            }
            let contents = messages.map { msg -> [String: Any] in
                let role = (msg["role"] as? String) == "assistant" ? "model" : "user"
                let text = (msg["content"] as? String) ?? ""
                return ["role": role, "parts": [["text": text]]]
            }
            bodyDict = ["contents": contents]

        case .ollama:
            endpointURL = config.baseURL.appendingPathComponent("api/chat")
            urlRequest = URLRequest(url: endpointURL)
            bodyDict = [
                "model": model,
                "stream": true,
                "messages": messages,
                "tools": toolDefs
            ]
        }

        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Sorted keys keep the body byte-stable across turns; Swift dictionary order is not, and any byte change
        // in the prefix would miss the provider's prompt cache.
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: bodyDict, options: [.sortedKeys])
        return urlRequest
    }
}
