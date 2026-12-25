import Foundation

/// Coalesces consecutive text, reasoning and command output deltas so streaming updates
/// mutate `threads` at most once per `interval` while flushing immediately
/// before non-delta events, cancellation/stop, and stream completion.
@MainActor
internal final class AskDeltaBatcher {
    // MARK: - Static Variables

    private static let maxTextInterval: Duration = .milliseconds(16)

    // MARK: - Variables

    private var text = ""
    private var reasoning = ""
    /// What each running command printed, by its step.
    private var output: [String: String] = [:]
    private var flushTask: Task<Void, Never>?
    private var flushAt: ContinuousClock.Instant?
    private var lastFlush: ContinuousClock.Instant
    private var hasFlushedText = false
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
        flushAt = nil
        guard !text.isEmpty || !reasoning.isEmpty || !output.isEmpty else { return }
        let flushedText = text
        let flushedReasoning = reasoning
        let flushedOutput = output
        text = ""
        reasoning = ""
        output = [:]
        if !flushedText.isEmpty { hasFlushedText = true }
        lastFlush = .now
        onFlush(flushedText, flushedReasoning, flushedOutput)
    }

    func cancel() {
        flushTask?.cancel()
        flushTask = nil
        flushAt = nil
    }

    private func schedule() {
        let effectiveInterval = text.isEmpty ? interval : min(interval, Self.maxTextInterval)
        let now = ContinuousClock.now
        let elapsed = now - lastFlush
        if (!hasFlushedText && !text.isEmpty) || elapsed >= effectiveInterval {
            flushNow()
            return
        }
        let target = lastFlush + effectiveInterval
        if let flushAt, flushAt <= target { return }
        flushTask?.cancel()
        flushAt = target
        let delay = effectiveInterval - elapsed
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flushNow()
        }
    }
}
