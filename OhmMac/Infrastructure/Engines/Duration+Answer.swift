private struct AnswerBox<Value>: @unchecked Sendable { let value: Value? }

@MainActor
private final class AnswerOnce<Answer> {
    var waiting: CheckedContinuation<AnswerBox<Answer>, Never>?
    var settled = false
    func finish(_ value: Answer?) {
        guard !settled else { return }
        settled = true
        waiting?.resume(returning: AnswerBox(value: value))
        waiting = nil
    }
}

extension Duration {
    // MARK: - Actions - Waiting

    /// What `ask` hands its callback, or nil when this long passes or the caller is cancelled first.
    /// A later answer is dropped.
    @MainActor
    func awaitAnswer<Answer>(_ ask: (@escaping @MainActor (Answer?) -> Void) -> Void) async -> Answer? {
        guard !Task.isCancelled, self > .zero else { return nil }
        let once = AnswerOnce<Answer>()
        let timer = Task { @MainActor in if (try? await Task.sleep(for: self)) != nil { once.finish(nil) } }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation {
                once.waiting = $0
                ask(once.finish)
            }
        } onCancel: {
            timer.cancel()
            Task { @MainActor in once.finish(nil) }
        }.value
    }
}
