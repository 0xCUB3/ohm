import Foundation

/// Coalesces consecutive text and reasoning deltas so streaming updates
/// mutate `threads` at most once per `interval` while flushing immediately
/// before non-delta events, cancellation/stop, and stream completion.
@MainActor
internal final class AskDeltaBatcher {
    // MARK: - Variables

    private var text = ""
    private var reasoning = ""
    private var flushTask: Task<Void, Never>?
    private var lastFlush: ContinuousClock.Instant
    private let interval: Duration
    private let onFlush: @MainActor (String, String) -> Void

    // MARK: - Initializers

    init(interval: Duration, onFlush: @escaping @MainActor (String, String) -> Void) {
        self.interval = interval
        self.lastFlush = .now - interval
        self.onFlush = onFlush
    }

    // MARK: - Actions

    func appendText(_ chunk: String) {
        text += chunk
        schedule()
    }

    func appendReasoning(_ chunk: String) {
        reasoning += chunk
        schedule()
    }

    func flushNow() {
        flushTask?.cancel()
        flushTask = nil
        guard !text.isEmpty || !reasoning.isEmpty else { return }
        let flushedText = text
        let flushedReasoning = reasoning
        text = ""
        reasoning = ""
        lastFlush = .now
        onFlush(flushedText, flushedReasoning)
    }

    func cancel() {
        flushTask?.cancel()
        flushTask = nil
    }

    private func schedule() {
        let elapsed = ContinuousClock.now - lastFlush
        if elapsed >= interval {
            flushNow()
            return
        }
        guard flushTask == nil else { return }
        let delay = interval - elapsed
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flushNow()
        }
    }
}
