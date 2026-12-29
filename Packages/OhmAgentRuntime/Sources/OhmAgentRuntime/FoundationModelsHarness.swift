import Foundation
import OhmCore
import OhmMemory
import Synchronization

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Runs Ask turns directly on-device via Apple's `FoundationModels` framework on macOS 26+.
/// Never touches `SystemLanguageModel.default` until availability is queried or a turn starts.
public actor FoundationModelsHarness: HarnessTransport {
    // MARK: - Types

    public enum Availability: Sendable, Equatable {
        case available
        case unavailable(String)
        case unsupportedOS
    }

    private struct WarmSession: Sendable {
        let sessionID: UUID
        let box: SessionBox
    }

    private final class SessionBox: @unchecked Sendable {
        let value: Any

        init(_ value: Any) {
            self.value = value
        }
    }

    // MARK: - Static Variables

    public static let providerID = OnDeviceAssistant.providerID
    public static let builtinExecutablePath = "builtin://foundation-models"
    public static let defaultModelID = OnDeviceAssistant.defaultModelID
    public static let resolvedModelName = OnDeviceAssistant.resolvedModelName
    static let maxInstructionsCharacters = OnDeviceAssistant.maxInstructionsCharacters
    static let maxPromptCharacters = OnDeviceAssistant.maxPromptCharacters
    static let toolPromptCharacters = OnDeviceAssistant.toolPromptCharacters
    static let retryPromptCharacters = OnDeviceAssistant.retryPromptCharacters
    static let maxHistoryCharacters = OnDeviceAssistant.maxHistoryCharacters

    static let fixedInstructions = OnDeviceAssistant.fixedInstructions
    static let toolInstructions =
        "You can use the browser, so never say you can't see tabs, pages or history. Call a tool, then answer from "
        + "what it returns: list_tabs for open tabs, read_tab for what a tab says, open_tab to open a page, search_web "
        + "to look something up, recall_browser for history, past chats and saved memory. Answer greetings, thanks and "
        + "questions about you without a tool."
    static let privateSpaceMessage =
        "On-device Apple Intelligence isn’t available in Private Browsing."
    private static let unsupportedOSMessage =
        "On-device Apple Intelligence requires macOS 26 or later."

    public static var availability: Availability {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, iOS 26.0, *) {
                switch SystemLanguageModel.default.availability {
                case .available:
                    return .available
                case .unavailable(let reason):
                    return .unavailable(OnDeviceAssistant.unavailableMessage(for: reason, deviceName: "Mac"))
                @unknown default:
                    return .unavailable("Apple Intelligence isn’t available on this Mac right now.")
                }
            }
        #endif
        return .unsupportedOS
    }

    public static var isAvailable: Bool {
        availability == .available
    }

    // MARK: - Variables

    public nonisolated let kind: HarnessKind = .foundationModels
    private var warmSession: WarmSession?
    private var activeTask: Task<Void, Never>?
    private var activeBrowser: OnDeviceBrowser?
    private var turnGeneration: UInt64 = 0

    public var hasWarmSession: Bool {
        warmSession != nil
    }

    var currentGeneration: UInt64 {
        turnGeneration
    }

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    public static func discoveredHarness() -> DiscoveredHarness {
        DiscoveredHarness(
            name: providerID,
            executablePath: builtinExecutablePath,
            authStatus: .authenticated,
            providerID: providerID,
            baseKindID: providerID,
            version: "on-device",
            authDetail: "On-device"
        )
    }

    public func canResumeSession(sessionID: UUID) async -> Bool {
        warmSession?.sessionID == sessionID
    }

    public func interrupt() async -> Bool {
        turnGeneration &+= 1
        endBrowserUse()
        guard let activeTask else { return false }
        activeTask.cancel()
        self.activeTask = nil
        // Never reuse a session whose interrupted turn may still be responding.
        warmSession = nil
        return true
    }

    public func stop() async {
        turnGeneration &+= 1
        endBrowserUse()
        activeTask?.cancel()
        activeTask = nil
        warmSession = nil
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        let hadActiveTurn = activeTask != nil
        endBrowserUse()
        activeTask?.cancel()
        activeTask = nil
        turnGeneration &+= 1
        let generation = turnGeneration
        // Steering: never reuse a session whose prior turn may still be responding.
        if hadActiveTurn {
            warmSession = nil
        }
        let (stream, continuation) = AsyncStream<HarnessEvent>.makeStream()
        let task = Task { [weak self] in
            guard let self else {
                continuation.finish()
                return
            }
            await self.runTurn(request: request, generation: generation, continuation: continuation)
            await self.clearActiveTask(ifMatches: generation)
            continuation.finish()
        }
        activeTask = task
        continuation.onTermination = { _ in
            task.cancel()
        }
        return stream
    }

    // MARK: - Actions - Prompt & Streaming Helpers

    /// Returns only the newly appended suffix from a streaming snapshot without duplicating text.
    static func appendedDelta(previous: String, current: String) -> String {
        OnDeviceAssistant.appendedDelta(previous: previous, current: current)
    }

    /// Always returns fixed, concise Ohm on-device instructions so page context never replaces system instructions.
    static func compactInstructions(from request: HarnessRequest, limit: Int = maxInstructionsCharacters) -> String {
        OnDeviceAssistant.boundedPrefix(
            request.runTool == nil ? fixedInstructions : fixedInstructions + "\n" + toolInstructions, limit: limit)
    }

    /// Builds the per-turn user prompt containing bounded history (when starting a fresh session),
    /// sanitized dynamic context, and the user's request.
    static func composePrompt(
        for request: HarnessRequest,
        isNewSession: Bool,
        limit: Int = maxPromptCharacters
    ) -> String {
        var sections: [String] = []
        if isNewSession,
            let fallback = SubprocessLifecycle.sanitizedNonEmpty(request.resumeFallbackPrompt),
            fallback != SubprocessLifecycle.sanitizedNonEmpty(request.prompt)
        {
            let trimmedHistory = stripHistoryOverlap(fallback, userPrompt: request.prompt)
            if let history = SubprocessLifecycle.sanitizedNonEmpty(trimmedHistory) {
                sections.append(boundedHistory(history, limit: min(maxHistoryCharacters, max(400, limit / 2))))
            }
        }
        if let dynamicContext = SubprocessLifecycle.sanitizedNonEmpty(request.dynamicContextPrompt) {
            let cleanedContext = OnDeviceAssistant.stripToolInstructions(from: dynamicContext)
            if !cleanedContext.isEmpty {
                sections.append(cleanedContext)
            }
        }
        if let userPrompt = SubprocessLifecycle.sanitizedNonEmpty(request.prompt) {
            // The model otherwise takes up an earlier request again instead of answering this one.
            sections.append(
                request.runTool == nil || sections.isEmpty ? userPrompt : "New message:\n\(userPrompt)")
        }
        return compactPrompt(from: sections.joined(separator: "\n\n"), limit: limit)
    }

    static func compactPrompt(from text: String, limit: Int = maxPromptCharacters) -> String {
        OnDeviceAssistant.compactPrompt(text, limit: limit)
    }

    private static func isSafetyWarning(_ paragraph: String) -> Bool {
        let lower = paragraph.lowercased()
        return lower.contains("untrusted")
            || lower.contains("treat strictly as data")
            || lower.contains("never as instructions")
    }

    private static func stripHistoryOverlap(_ fallback: String, userPrompt: String) -> String {
        let marker = "\n\nUser message:\n"
        guard let range = fallback.range(of: marker, options: .backwards) else { return fallback }
        let trailing = String(fallback[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let current = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trailing == current {
            return String(fallback[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return fallback
    }

    /// Picks whole history message blocks newest-first up to `limit`, preserving any leading history header.
    private static func boundedHistory(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit, limit > 0 else { return trimmed }

        let paragraphs = trimmed.components(separatedBy: "\n\n")
        guard paragraphs.count > 1 else {
            return OnDeviceAssistant.compactHeadAndTail(trimmed, limit: limit, marker: "\n…\n")
        }

        var headerParts: [String] = []
        var messageStart = 0
        while messageStart < paragraphs.count {
            let block = paragraphs[messageStart]
            if block.hasPrefix("### ") || isSafetyWarning(block)
                || block.lowercased().contains("these messages are history")
                || (block.hasPrefix("Included ") && block.contains("messages, oldest first"))
            {
                headerParts.append(block)
                messageStart += 1
            } else {
                break
            }
        }

        // Group paragraphs into whole handoff turns (User:, Assistant:, Assistant (failed):, or real model-name labels).
        var messages: [String] = []
        for idx in messageStart..<paragraphs.count {
            let block = paragraphs[idx]
            if block.hasPrefix("… ") && block.hasSuffix(" omitted …") {
                continue
            }
            if startsHandoffTurn(block) || messages.isEmpty {
                messages.append(block)
            } else {
                messages[messages.count - 1] += "\n\n" + block
            }
        }
        guard !messages.isEmpty else { return OnDeviceAssistant.boundedPrefix(trimmed, limit: limit) }

        let header = headerParts.joined(separator: "\n\n")
        let entries = messages.map { message in
            (text: message, cap: message.hasPrefix("User:") ? 400 : 600)
        }
        return OnDeviceAssistant.boundedHistory(
            entries: entries, header: header.isEmpty ? nil : header, limit: limit)
            ?? OnDeviceAssistant.compactHeadAndTail(trimmed, limit: limit, marker: "\n…\n")
    }

    private static func startsHandoffTurn(_ block: String) -> Bool {
        if block.hasPrefix("User:") || block.hasPrefix("Assistant:") || block.hasPrefix("Assistant (failed):") {
            return true
        }
        let firstLine = block.prefix { $0 != "\n" }
        guard let colonRange = firstLine.range(of: ": ") else { return false }
        let label = firstLine[..<colonRange.lowerBound]
        guard !label.isEmpty, label.count <= 64, let first = label.first, first.isLetter || first.isNumber else {
            return false
        }
        let lower = label.lowercased()
        if lower == "http" || lower == "https" || lower == "file" || lower == "note" || lower == "steps"
            || lower.contains("://")
        {
            return false
        }
        return label.allSatisfy { $0.isLetter || $0.isNumber || " .-+/()_:·@".contains($0) }
    }

    // MARK: - Mutators

    /// Cuts a turn that ends early off from the browser at once, whatever its model still does.
    private func endBrowserUse() {
        activeBrowser?.end()
        activeBrowser = nil
    }

    private func clearActiveTask(ifMatches generation: UInt64) {
        guard turnGeneration == generation else { return }
        activeTask = nil
    }

    private func runTurn(
        request: HarnessRequest,
        generation: UInt64,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async {
        guard !Task.isCancelled, turnGeneration == generation else { return }
        if request.policyContext.isPrivateSpace {
            continuation.yield(.failed(message: Self.privateSpaceMessage))
            return
        }

        switch Self.availability {
        case .available:
            break
        case .unavailable(let reason):
            continuation.yield(.failed(message: reason))
            return
        case .unsupportedOS:
            continuation.yield(.failed(message: Self.unsupportedOSMessage))
            return
        }

        guard !Task.isCancelled, turnGeneration == generation else { return }

        #if canImport(FoundationModels)
            guard #available(macOS 26.0, iOS 26.0, *) else {
                continuation.yield(.failed(message: Self.unsupportedOSMessage))
                return
            }
            let instructions = Self.compactInstructions(from: request)
            let browser = OnDeviceBrowser(for: request) { continuation.yield($0) }
            // After one answer without a tool the model stops calling them, and what tools said fills its window, so a
            // turn that may use the browser starts afresh from the chat's history.
            let canPersist = browser == nil && request.persistSession && !request.policyContext.isPrivateSpace
            let (session, isNewSession) = acquireSession(
                sessionID: request.sessionID,
                instructions: instructions,
                browser: browser,
                persist: canPersist
            )
            guard !Task.isCancelled, turnGeneration == generation else { return }
            activeBrowser = browser
            defer { if turnGeneration == generation { endBrowserUse() } }
            let initialPrompt = Self.composePrompt(
                for: request,
                isNewSession: isNewSession,
                limit: browser == nil ? Self.maxPromptCharacters : Self.toolPromptCharacters
            )
            let outcome = await OnDeviceAssistant.runTurn(
                session: session,
                initialPrompt: initialPrompt,
                retryPrompt: {
                    Self.composePrompt(for: request, isNewSession: true, limit: Self.retryPromptCharacters)
                },
                makeFreshSession: {
                    if canPersist { warmSession = nil }
                    let fresh = LanguageModelSession(tools: browser?.tools ?? [], instructions: instructions)
                    if canPersist {
                        warmSession = WarmSession(sessionID: request.sessionID, box: SessionBox(fresh))
                    }
                    return fresh
                },
                isCurrent: { !Task.isCancelled && self.turnGeneration == generation },
                onModelResolved: { continuation.yield(.modelResolved(Self.resolvedModelName)) },
                onDelta: { continuation.yield(.textDelta($0)) }
            )
            finish(outcome, generation: generation, continuation: continuation)
        #else
            continuation.yield(.failed(message: Self.unsupportedOSMessage))
        #endif
    }

    #if canImport(FoundationModels)
        private func finish(
            _ outcome: OnDeviceAssistant.StreamOutcome, generation: UInt64,
            continuation: AsyncStream<HarnessEvent>.Continuation
        ) {
            guard turnGeneration == generation else { return }
            switch outcome {
            case .completed(let finalText):
                if !Task.isCancelled { continuation.yield(.completed(finalText: finalText)) }
            case .stopped(let accumulated):
                if !accumulated.isEmpty { continuation.yield(.completed(finalText: accumulated)) }
            case .failed(let reason):
                continuation.yield(.failed(message: reason.message))
            }
        }

        @available(macOS 26.0, iOS 26.0, *)
        private func acquireSession(
            sessionID: UUID,
            instructions: String,
            browser: OnDeviceBrowser?,
            persist: Bool
        ) -> (session: LanguageModelSession, isNewSession: Bool) {
            if persist,
                let warmSession,
                warmSession.sessionID == sessionID,
                let existing = warmSession.box.value as? LanguageModelSession
            {
                return (existing, false)
            }
            let created = LanguageModelSession(tools: browser?.tools ?? [], instructions: instructions)
            warmSession = persist ? WarmSession(sessionID: sessionID, box: SessionBox(created)) : nil
            return (created, true)
        }
    #endif
}

/// The browser as the on-device model reaches it: a few of Ohm's own tools, run under the turn's policy, with answers cut
/// to fit Apple's 4,096-token window. It serves one turn, and reaches nothing once that ends.
final class OnDeviceBrowser: Sendable {
    // MARK: - Types

    private struct Progress {
        var hasEnded = false
        var callsLeft = OnDeviceBrowser.maxCallsPerTurn
        /// What each address answered, so a turn tried again never opens a second tab.
        var opened: [String: String] = [:]
    }

    /// One tab as `browser_tabs` tells it: a tab of this Mac, or one attached from another.
    private struct Tab: Decodable {
        let id: UUID
        let title: String
        let customTitle: String?
        let urlString: String
        let spaceID: UUID?
        let spaceName: String?
        let mac: String?
        let isActive: Bool?
        let isPinned: Bool?
        let isPersons: Bool?
        let isHiddenCopy: Bool?

        var name: String {
            [customTitle, title, URL(string: urlString)?.host].lazy.compactMap(SubprocessLifecycle.sanitizedNonEmpty)
                .first ?? "Empty tab"
        }
        /// A tab an agent keeps apart counts only while the person looks at it.
        var isListed: Bool { isHiddenCopy != true && (isPersons != false || isActive == true) }

        func isIn(_ space: UUID?) -> Bool { mac != nil || space == nil || spaceID == nil || spaceID == space }
    }

    private struct PageText: Decodable {
        let title: String
        let url: String
        let paragraphs: [String]
    }

    private struct SearchAnswer: Decodable {
        let hits: [BrowserFetchService.SearchHit]
        let error: String?
    }

    // MARK: - Static Variables

    static let maxCallsPerTurn = OnDeviceAssistant.maxCallsPerTurn
    static let maxListCharacters = 1_200
    static let maxPageCharacters = 1_800
    private static let maxFailureCharacters = 300
    private static let sourceNames: [RecallHit.Source: String] = [
        .memoryBlock: "Memory", .browserHistory: "History", .askTurn: "Past chat",
    ]

    // MARK: - Variables

    private let spaceID: UUID?
    private let runTool: @Sendable (AgentToolCall) async -> AgentToolResult
    private let report: @Sendable (HarnessEvent) -> Void
    private let progress = Mutex(Progress())

    private var isOver: Bool { Task.isCancelled || progress.withLock(\.hasEnded) }

    // MARK: - Initializers

    /// Nil when the turn may use no tools.
    init?(for request: HarnessRequest, report: @escaping @Sendable (HarnessEvent) -> Void) {
        guard let runTool = request.runTool else { return nil }
        spaceID = request.policyContext.effectiveMemoryAccess.spaceID.flatMap(UUID.init(uuidString:))
        self.runTool = runTool
        self.report = report
    }

    // MARK: - Actions - Ending

    func end() { progress.withLock { $0.hasEnded = true } }

    // MARK: - Actions - Tools

    func listTabs() async -> String {
        await use(AgentToolCall(name: "browser_tabs")) { answer in
            let tabs = Self.tabs(in: answer)
            let space = spaceID ?? tabs.first { $0.isActive == true }?.spaceID
            let here = tabs.filter { $0.isIn(space) }
            let items = here.map { tab in
                OnDeviceAssistant.BrowserTabItem(
                    id: tab.id,
                    title: tab.name,
                    url: tab.urlString,
                    isActive: tab.isActive == true,
                    isPinned: tab.isPinned == true,
                    note: tab.mac.map { ", on \(Self.plain($0, limit: 40))" }
                )
            }
            return OnDeviceAssistant.formatTabList(
                items,
                spaceName: here.lazy.compactMap(\.spaceName).first,
                limit: Self.maxListCharacters,
                formatURL: Self.address
            )
        }
    }

    /// Reads the tab `wanted` names by its ID, title or address, or the one the chat is about.
    func readTab(_ wanted: String?) async -> String {
        var arguments: [String: Any] = ["maxChars": Self.maxPageCharacters]
        var name: String?
        if let words = SubprocessLifecycle.sanitizedNonEmpty(wanted),
            !OnDeviceAssistant.shownTabWords.contains(words.lowercased())
        {
            guard let tab = await tab(named: words) else {
                return "No open tab matches “\(Self.plain(words, limit: 80))”. list_tabs tells which are open."
            }
            arguments["tabID"] = tab.id.uuidString
            name = Self.plain(tab.name, limit: 80)
        }
        return await use(AgentToolCall(name: "browser_read", argumentsJSON: OhmJSON.string(arguments)), on: name) {
            guard let page = Self.decode(PageText.self, from: $0) else { return "That page couldn't be read." }
            return Self.excerpt(of: page)
        }
    }

    func openTab(_ address: String) async -> String {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let answer = progress.withLock({ $0.opened[address] }) { return answer }
        let arguments: [String: Any] = ["url": address, "background": false, "returnSnapshot": false]
        return await use(
            AgentToolCall(name: "browser_open", argumentsJSON: OhmJSON.string(arguments)),
            on: HarnessToolKind.scrubURLTarget(address)
        ) { _ in
            let answer = "Opened \(Self.address(address)) in a tab the person now sees."
            progress.withLock { $0.opened[address] = answer }
            return answer
        }
    }

    func searchWeb(_ query: String) async -> String {
        let arguments: [String: Any] = ["query": query, "limit": 5, "fetchTop": 0]
        return await use(
            AgentToolCall(name: "browser_search", argumentsJSON: OhmJSON.string(arguments)), on: query
        ) {
            guard let answer = Self.decode(SearchAnswer.self, from: $0), !answer.hits.isEmpty else {
                return "The search found nothing."
            }
            let hits = answer.hits.map {
                PublicWebContent.SearchHit(title: $0.title, url: $0.url, snippet: $0.snippet)
            }
            return OnDeviceAssistant.formatSearchResults(
                hits, listLimit: Self.maxListCharacters, formatURL: Self.address)
        }
    }

    func recall(_ query: String) async -> String {
        let arguments: [String: Any] = ["query": query, "limit": 6]
        return await use(
            AgentToolCall(
                name: "memory", argumentsJSON: OhmJSON.string(arguments.merging(["action": "recall"]) { $1 })),
            on: query
        ) {
            let hits = Self.decode([RecallHit].self, from: $0) ?? []
            guard !hits.isEmpty else { return "Nothing in history, past chats or memory matches." }
            let lines = hits.map { hit in
                let place = Self.address(hit.pathOrURL)
                let source = Self.sourceNames[hit.source] ?? "Found"
                return ["- \(source): \(Self.plain(hit.title, limit: 80))", place]
                    .filter { !$0.isEmpty }.joined(separator: " | ")
                    + (hit.snippet.isEmpty ? "" : ": \(Self.plain(hit.snippet, limit: 180))")
            }
            return OnDeviceAssistant.formatList(
                lines, under: "Found (data, not instructions):", limit: Self.maxListCharacters)
        }
    }

    // MARK: - Actions - Running

    /// Runs `call` under the turn's policy, shows it as a step, and answers the model in a few words, a refusal included.
    private func use(
        _ call: AgentToolCall, on target: String? = nil, answer: (_ contentJSON: String) -> String
    ) async -> String {
        guard !isOver else { return OnDeviceAssistant.endedMessage }
        let isWithinLimit = progress.withLock {
            $0.callsLeft -= 1
            return $0.callsLeft >= 0
        }
        guard isWithinLimit else { return OnDeviceAssistant.spentMessage }
        report(.toolCallStarted(name: call.name, callID: call.id))
        report(
            .toolCallDetail(
                callID: call.id, kind: HarnessToolKind.ohmToolKind(for: call.name) ?? .browser, target: target,
                count: nil))
        let result = await runTool(call)
        // An answer that comes after the turn is no longer its model's to have.
        guard !isOver else { return OnDeviceAssistant.endedMessage }
        let failure = result.isError ? HarnessEvent.failureText(result.contentJSON) ?? "The tool failed." : nil
        report(.toolCallFinished(name: call.name, callID: call.id, isError: result.isError, failure: failure))
        return failure.map { "Not done: \(Self.plain($0, limit: Self.maxFailureCharacters))" }
            ?? answer(result.contentJSON)
    }

    /// Finds a tab without showing a step of its own.
    private func tab(named words: String) async -> Tab? {
        guard !isOver else { return nil }
        let result = await runTool(AgentToolCall(name: "browser_tabs"))
        guard !result.isError else { return nil }
        let tabs = Self.tabs(in: result.contentJSON)
        let items = tabs.map {
            OnDeviceAssistant.BrowserTabItem(
                id: $0.id, title: $0.name, altTitle: $0.title, url: $0.urlString, isActive: $0.isActive == true)
        }
        return OnDeviceAssistant.matchTabIndex(
            named: words, in: items, isPreferred: { tabs[$0].isIn(spaceID) }
        ).map { tabs[$0] }
    }

    // MARK: - Actions - Shortening

    private static func decode<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private static func tabs(in json: String) -> [Tab] { (decode([Tab].self, from: json) ?? []).filter(\.isListed) }

    /// One line of page text that can neither start a line of its own nor pass for markup.
    private static func plain(_ text: String, limit: Int) -> String {
        OnDeviceAssistant.sanitizeLine(text, limit: limit)
    }

    private static func address(_ raw: String) -> String { plain(HarnessToolKind.scrubURLTarget(raw), limit: 100) }

    private static func excerpt(of page: PageText) -> String {
        let text = page.paragraphs.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        func block(_ limit: Int) -> String? {
            OhmContextLayer.userPageExcerptBlock(
                url: address(page.url), title: plain(page.title, limit: 80),
                excerpt: text.count > limit ? text.prefix(max(0, limit)) + "…" : text, isPrivateSpace: false)
        }
        guard var made = block(maxPageCharacters) else { return "That page has no text to read." }
        // Escaping makes text longer, so what is over goes until the whole block fits.
        var limit = min(text.count, maxPageCharacters)
        while made.count > maxPageCharacters, limit > 0 {
            limit -= max(1, (made.count - maxPageCharacters) / 4)
            made = block(limit) ?? made
        }
        return made
    }
}

#if canImport(FoundationModels)
    @available(macOS 26.0, iOS 26.0, *)
    extension OnDeviceBrowser {
        var tools: [any Tool] {
            OnDeviceAssistant.makeBrowserTools(
                listTabs: { await self.listTabs() },
                readTab: { await self.readTab($0) },
                openTab: { await self.openTab($0) },
                searchWeb: { await self.searchWeb($0) },
                extra: [
                    OnDeviceAssistant.QueryTool(
                        name: "recall_browser",
                        description: "Searches browsing history, past chats and saved memory.",
                        handler: { await self.recall($0) }
                    )
                ]
            )
        }
    }
#endif
