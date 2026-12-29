import Foundation

/// What an agent the person allowed asks of one page's engine: scripts in
/// the agent's own world or the page's, input, the page's console and
/// network activity, and rendering while no window shows the page. Like
/// the rest of the direct path, none of it changes browser state.
extension EnginePage {
    // MARK: - Types

    /// One consumer's scoped hold keeping a hidden page rendering until released.
    struct RenderingHold {
        let token: UUID
        let pageID: UUID
    }

    private struct RenderingHoldState {
        weak var page: EnginePage?
        var holders: [UUID: CGSize]
        var defaultTokens: [UUID]
    }

    // MARK: - Static Variables

    private static var renderingHolds: [UUID: RenderingHoldState] = [:]

    // MARK: - Actions - Scripts

    /// Runs `source`, the body of an async function, in the page's main
    /// frame in `world`, and answers how it settled, or nil when the page
    /// has no document, went away, took longer than `timeout`, or the caller was cancelled.
    func evaluate(
        _ source: String, in world: PageScriptWorld, timeout: Duration
    ) async -> PageScriptEvaluated? {
        let evaluationID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                agentWaits.wait(forEvaluation: evaluationID, continuation)
                guard !Task.isCancelled, !closed,
                    pages.request(
                        EvaluatePageScript(pageID: id, evaluationID: evaluationID, source: source, world: world))
                else {
                    agentWaits.expire(evaluationID)
                    return
                }
                expire(evaluationID, after: timeout)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.agentWaits.expire(evaluationID) }
        }
    }

    /// The page's frames of other sites that scripts reach one by one, or none when the engine doesn't say in time.
    func agentFrames(within limit: Duration = .seconds(3)) async -> [any EnginePageFrame] {
        guard !closed else { return [] }
        return (try? await Self.answer(within: limit) { [pages, id] in await pages.agentFrames(in: id) }) ?? []
    }

    /// What `work` answers, or nil once `limit` is over. An engine can leave a question open for good, as when a frame
    /// goes while it is asked, and the agent goes on without it.
    static func answer<Value>(
        within limit: Duration, _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value? {
        let once = Once<Value>()
        await withCheckedContinuation { continuation in
            once.continuation = continuation
            once.timer = Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.end(.success(nil))
            }
            Task { @MainActor in
                do { once.end(.success(try await work())) } catch { once.end(.failure(error)) }
            }
        }
        return try once.result?.get()
    }

    /// The first of an answer and the end of its time, which the other then can't change.
    @MainActor
    private final class Once<Value> {
        var continuation: CheckedContinuation<Void, Never>?
        var timer: Task<Void, Never>?
        private(set) var result: Result<Value?, any Error>?

        func end(_ result: Result<Value?, any Error>) {
            guard self.result == nil else { return }
            self.result = result
            timer?.cancel()
            continuation?.resume()
            continuation = nil
        }
    }

    // MARK: - Actions - Input

    /// Delivers `input` to the page, and answers how it went, or nil when
    /// the engine refused it, the page went away, it took longer than
    /// `timeout`, or the caller was cancelled before it went out.
    func deliver(_ input: EnginePageInput, timeout: Duration) async -> PageInputDelivered? {
        let inputID = UUID()
        return await withCheckedContinuation { continuation in
            agentWaits.wait(forInput: inputID, continuation)
            guard !Task.isCancelled, !closed, input.send(to: pages, pageID: id, inputID: inputID) else {
                agentWaits.refuse(inputID)
                return
            }
            expire(inputID, after: timeout)
        }
    }

    /// Returns once the engine has said how it delivered every input it took
    /// for the page, waits that ran out included, or the page went.
    func inputsDelivered() async {
        await withCheckedContinuation { continuation in
            agentWaits.waitForDeliveries(continuation)
        }
    }

    // MARK: - Actions - Activity

    /// Starts or stops keeping the page's console messages and network
    /// requests. Stopping forgets what the page kept.
    @discardableResult
    func observeActivity(_ observing: Bool) -> Bool {
        !closed && pages.request(ObservePageActivity(pageID: id, observing: observing))
    }

    /// The console messages the page kept after sequence `after`.
    func console(after: Int64) -> PageConsoleLog {
        closed ? PageConsoleLog(messages: [], dropped: 0) : pages.request(ReadPageConsole(pageID: id, after: after))
    }

    /// The network requests the page kept after sequence `after`.
    func network(after: Int64) -> PageNetworkLog {
        closed ? PageNetworkLog(requests: [], dropped: 0) : pages.request(ReadPageNetwork(pageID: id, after: after))
    }

    // MARK: - Actions - Rendering

    /// Acquires a scoped rendering hold at `size` while no window shows the page.
    /// Pass the returned token to `releaseRendering(_:)` when this consumer finishes.
    func acquireRenderingHold(size: CGSize) -> RenderingHold? {
        guard !closed else { return nil }
        Self.pruneStaleRenderingHolds()
        let token = UUID()
        var state =
            Self.renderingHolds[id].flatMap { $0.page === self ? $0 : nil }
            ?? RenderingHoldState(page: self, holders: [:], defaultTokens: [])
        if state.holders.isEmpty {
            guard pages.request(HoldPageRendering(pageID: id, held: true, width: size.width, height: size.height))
            else { return nil }
        }
        state.holders[token] = size
        Self.renderingHolds[id] = state
        return RenderingHold(token: token, pageID: id)
    }

    /// Releases a previously acquired rendering hold. Stops engine rendering only
    /// once no active hold remains for this page.
    @discardableResult
    func releaseRendering(_ hold: RenderingHold) -> Bool {
        guard hold.pageID == id else { return false }
        return releaseRenderingToken(hold.token)
    }

    /// Keeps the page rendering at `size` while no window shows it, or lets it rest
    /// for this caller. Nested calls without a token are reference-counted so one
    /// consumer finishing never dismantles another consumer's active stage.
    @discardableResult
    func holdRendering(_ held: Bool, size: CGSize) -> Bool {
        guard !closed else {
            Self.renderingHolds[id] = nil
            return false
        }
        Self.pruneStaleRenderingHolds()
        if held {
            var state =
                Self.renderingHolds[id].flatMap { $0.page === self ? $0 : nil }
                ?? RenderingHoldState(page: self, holders: [:], defaultTokens: [])
            let token = UUID()
            if state.holders.isEmpty {
                guard pages.request(HoldPageRendering(pageID: id, held: true, width: size.width, height: size.height))
                else { return false }
            }
            state.holders[token] = size
            state.defaultTokens.append(token)
            Self.renderingHolds[id] = state
            return true
        }
        guard var state = Self.renderingHolds[id], state.page === self else {
            Self.renderingHolds[id] = nil
            return !closed
        }
        guard let token = state.defaultTokens.popLast() else { return !closed }
        Self.renderingHolds[id] = state
        return releaseRenderingToken(token)
    }

    // MARK: - Mutators

    @discardableResult
    private func releaseRenderingToken(_ token: UUID) -> Bool {
        guard var state = Self.renderingHolds[id], state.page === self else {
            Self.renderingHolds[id] = nil
            return false
        }
        guard state.holders.removeValue(forKey: token) != nil else { return !closed }
        if state.holders.isEmpty {
            Self.renderingHolds[id] = nil
            return !closed && pages.request(HoldPageRendering(pageID: id, held: false, width: 0, height: 0))
        }
        Self.renderingHolds[id] = state
        return !closed
    }

    private static func pruneStaleRenderingHolds() {
        renderingHolds = renderingHolds.filter {
            guard let page = $0.value.page else { return false }
            return !page.closed
        }
    }

    private func expire(_ id: UUID, after timeout: Duration) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.agentWaits.expire(id)
        }
    }
}
