import Foundation
import OhmCore
import OhmDeviceLink

@testable import Ohm

/// Configurable in-memory `BrowserAskBackend` double shared across `OhmTests`.
@MainActor
final class TestBrowserAskBackend: BrowserAskBackend {
    // MARK: - Variables

    var providerList: [BrowserAskProvider]
    var defaultProviderID: String?
    var stopsStreamOnStop: Bool
    var takesAnswers: Bool
    var nextTitle: String?
    var mac: BrowserAskHostedChats?
    var hosted: [UUID: [BrowserAskHostedChat]] = [:]
    var delayList = false
    var pendingList: CheckedContinuation<Void, Never>?
    var hostedFolders: [ChatFolder] = []
    var hostedState = BrowserAskTurnState.done
    var takesChanges = true
    var receipts: [UUID: [BrowserAskMemoryReceipt]]?
    var holdNextFetch = false

    var providersHandler: (@MainActor () async -> [BrowserAskProvider])?
    var settingsPatchHandler: (@MainActor (RemoteProviderSettingsPatch) async -> RemoteProviderSettingsSnapshot?)?
    var chatsHandler: (@MainActor (UUID) async throws -> BrowserAskHostedChats)?
    var turnsHandler: (@MainActor (UUID, UUID) async throws -> [BrowserAskTurn])?
    var moveHandler: (@MainActor (ChatMoveRequest, @MainActor (ChatMoveProgress) -> Void) async -> ChatMoveAnswer)?

    private(set) var requests: [BrowserAskTurnRequest] = []
    private(set) var forgottenThreadIDs: [UUID] = []
    private(set) var resetThreadIDs: [UUID] = []
    private(set) var stopsAsked: [UUID] = []
    private(set) var answers: [Bool] = []
    private(set) var titleRequests: [ChatTitleRequest] = []
    private(set) var changes: [UUID: ChatChange] = [:]

    private var turnContinuations: [UUID: AsyncStream<BrowserAskEvent>.Continuation] = [:]
    private var threadContinuations: [UUID: AsyncStream<BrowserAskEvent>.Continuation] = [:]
    private var threadIDByTurnID: [UUID: UUID] = [:]
    private var activeTurnIDByThreadID: [UUID: UUID] = [:]
    private var lastRequests: [UUID: BrowserAskTurnRequest] = [:]
    private var lastTurnID: UUID?
    private var runCount = 0
    private var consumedRuns = 0
    private var runWaiters: [CheckedContinuation<Void, Never>] = []
    private var threadRunWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var heldTitles: [CheckedContinuation<Void, Never>] = []
    private var didStartFetch = false
    private var fetchStarted: CheckedContinuation<Void, Never>?
    private var heldFetch: CheckedContinuation<Void, Never>?

    // MARK: - Initializers

    init(
        providers: [BrowserAskProvider] = [],
        defaultProviderID: String? = nil,
        stopsStreamOnStop: Bool = false,
        takesAnswers: Bool = false,
        receipts: [UUID: [BrowserAskMemoryReceipt]]? = nil
    ) {
        self.providerList = providers
        self.defaultProviderID = defaultProviderID
        self.stopsStreamOnStop = stopsStreamOnStop
        self.takesAnswers = takesAnswers
        self.receipts = receipts
    }

    // MARK: - Actions - BrowserAskBackend

    func providers() async -> [BrowserAskProvider] {
        if let providersHandler { return await providersHandler() }
        return providerList
    }

    func providerCatalog() async -> (providers: [BrowserAskProvider], defaultProviderID: String?) {
        (await providers(), defaultProviderID)
    }

    func applyProviderSettingsPatch(_ patch: RemoteProviderSettingsPatch) async -> RemoteProviderSettingsSnapshot? {
        await settingsPatchHandler?(patch)
    }

    func title(for request: ChatTitleRequest, hostDeviceID _: UUID?) async -> String? {
        titleRequests.append(request)
        await withCheckedContinuation { heldTitles.append($0) }
        return nextTitle
    }

    func run(_ request: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        lastRequests[request.threadID] = request
        requests.append(request)
        lastTurnID = request.turnID
        return AsyncStream { continuation in
            self.turnContinuations[request.turnID] = continuation
            self.threadContinuations[request.threadID] = continuation
            self.threadIDByTurnID[request.turnID] = request.threadID
            self.activeTurnIDByThreadID[request.threadID] = request.turnID
            self.runCount += 1
            if let waiter = self.runWaiters.first {
                self.runWaiters.removeFirst()
                self.consumedRuns = self.runCount
                waiter.resume()
            }
            let threadWaiters = self.threadRunWaiters.removeValue(forKey: request.threadID) ?? []
            for waiter in threadWaiters { waiter.resume() }
        }
    }

    func stop(threadID: UUID, turnID _: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {
        if stopsStreamOnStop { finish(threadID: threadID) }
    }

    func stopSession(_ sessionID: UUID, on _: UUID) async -> Bool? {
        stopsAsked.append(sessionID)
        return mac == nil ? nil : true
    }

    func answer(approvalID _: UUID, allowed: Bool, always _: Bool, hostDeviceID _: UUID?) async -> Bool {
        answers.append(allowed)
        return takesAnswers
    }

    func forget(threadID: UUID) {
        forgottenThreadIDs.append(threadID)
    }

    func resetSession(threadID: UUID) {
        resetThreadIDs.append(threadID)
    }

    func moveChat(
        _ request: ChatMoveRequest, on _: UUID, onProgress: @escaping @MainActor (ChatMoveProgress) -> Void
    ) async throws -> ChatMoveAnswer {
        guard let moveHandler else { throw CancellationError() }
        return await moveHandler(request, onProgress)
    }

    func chats(on macID: UUID) async throws -> BrowserAskHostedChats {
        if let chatsHandler { return try await chatsHandler(macID) }
        if let mac { return mac }
        guard let chats = hosted[macID] else { throw DeviceLinkError.timeout }
        if delayList {
            delayList = false
            await withCheckedContinuation { pendingList = $0 }
        }
        return .init(chats: chats, folders: hostedFolders)
    }

    func turns(of sessionID: UUID, on macID: UUID) async throws -> [BrowserAskTurn] {
        if let turnsHandler { return try await turnsHandler(sessionID, macID) }
        guard let chat = hosted[macID]?.first(where: { $0.thread.id == sessionID }) else {
            throw DeviceLinkError.timeout
        }
        return [BrowserAskTurn(id: sessionID, prompt: "Go", reply: chat.thread.title, state: hostedState)]
    }

    func change(_ sessionID: UUID, _ change: ChatChange, on _: UUID) async -> Bool {
        if takesChanges { changes[sessionID] = change }
        return takesChanges
    }

    func memoryReceipts(sessionID _: UUID, hostDeviceID _: UUID) async -> [UUID: [BrowserAskMemoryReceipt]]? {
        if holdNextFetch {
            holdNextFetch = false
            didStartFetch = true
            fetchStarted?.resume()
            fetchStarted = nil
            await withCheckedContinuation { heldFetch = $0 }
        }
        return receipts
    }

    func shutdown() async {}

    // MARK: - Actions - Test Controls

    func waitForRun() async {
        if runCount > consumedRuns {
            consumedRuns = runCount
            return
        }
        await withCheckedContinuation { runWaiters.append($0) }
    }

    func waitForRun(threadID: UUID) async {
        if lastRequests[threadID] != nil { return }
        await withCheckedContinuation { threadRunWaiters[threadID, default: []].append($0) }
    }

    func waitForRun(count: Int) async {
        while lastRequests.count < count { await Task.yield() }
    }

    func lastRequest(for threadID: UUID) -> BrowserAskTurnRequest? {
        lastRequests[threadID]
    }

    func emit(_ event: BrowserAskEvent) {
        guard let lastTurnID else { return }
        emit(event, for: lastTurnID)
    }

    func emit(_ event: BrowserAskEvent, for id: UUID) {
        (turnContinuations[id] ?? threadContinuations[id])?.yield(event)
    }

    func emit(_ event: BrowserAskEvent, threadID: UUID) {
        threadContinuations[threadID]?.yield(event)
    }

    func finish(for id: UUID) {
        if let continuation = turnContinuations.removeValue(forKey: id) {
            continuation.finish()
            if let threadID = threadIDByTurnID.removeValue(forKey: id),
                activeTurnIDByThreadID[threadID] == id
            {
                activeTurnIDByThreadID.removeValue(forKey: threadID)
                threadContinuations.removeValue(forKey: threadID)
            }
        } else {
            finish(threadID: id)
        }
    }

    func finish(threadID: UUID) {
        threadContinuations.removeValue(forKey: threadID)?.finish()
        if let turnID = activeTurnIDByThreadID.removeValue(forKey: threadID) {
            threadIDByTurnID.removeValue(forKey: turnID)
            turnContinuations.removeValue(forKey: turnID)
        }
    }

    func finishStream() {
        guard let lastTurnID else { return }
        finish(for: lastTurnID)
    }

    func complete(_ threadID: UUID, _ reply: String = "Done") {
        emit(.completed(reply), threadID: threadID)
        finish(threadID: threadID)
    }

    func answerTitle() async {
        while heldTitles.isEmpty { await Task.yield() }
        heldTitles.removeFirst().resume()
    }

    func waitForFetchStart() async {
        if didStartFetch { return }
        await withCheckedContinuation { fetchStarted = $0 }
    }

    func releaseHeldFetch() {
        heldFetch?.resume()
        heldFetch = nil
    }
}
