import Foundation

/// Coalesces consecutive text, reasoning and command output deltas so streaming updates
/// mutate `threads` at most once per `interval` while flushing immediately
/// before non-delta events, cancellation/stop, and stream completion.
@MainActor
internal final class AskDeltaBatcher {
    // MARK: - Variables

    private var text = ""
    private var reasoning = ""
    /// What each running command printed, by its step.
    private var output: [String: String] = [:]
    private var flushTask: Task<Void, Never>?
    private var lastFlush: ContinuousClock.Instant
    private let interval: Duration
    private let onFlush: @MainActor (String, String, [String: String]) -> Void

    // MARK: - Initializers

    init(interval: Duration, onFlush: @escaping @MainActor (String, String, [String: String]) -> Void) {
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

    func appendOutput(_ chunk: String, of step: String) {
        output[step, default: ""] += chunk
        schedule()
    }

    func flushNow() {
        flushTask?.cancel()
        flushTask = nil
        guard !text.isEmpty || !reasoning.isEmpty || !output.isEmpty else { return }
        let flushedText = text
        let flushedReasoning = reasoning
        let flushedOutput = output
        text = ""
        reasoning = ""
        output = [:]
        lastFlush = .now
        onFlush(flushedText, flushedReasoning, flushedOutput)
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
