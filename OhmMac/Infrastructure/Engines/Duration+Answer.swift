extension Duration {
    // MARK: - Actions - Waiting

    /// What `ask` hands its callback, or nil when this long passes first. A
    /// later answer is dropped.
    @MainActor
    func awaitAnswer<Answer: Sendable>(
        _ ask: (@escaping @MainActor (Answer?) -> Void) -> Void
    ) async -> Answer? {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Answer?, Never>? = continuation
            let finish: @MainActor (Answer?) -> Void = { answer in
                waiting?.resume(returning: answer)
                waiting = nil
            }
            ask(finish)
            Task {
                try? await Task.sleep(for: self)
                finish(nil)
            }
        }
    }
}
