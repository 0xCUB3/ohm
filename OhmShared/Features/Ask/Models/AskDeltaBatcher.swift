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
    private var lastTextFlush: ContinuousClock.Instant
    private var hasFlushedText = false
    private let interval: Duration
    private let onFlush: @MainActor (String, String, [String: String]) -> Void

    // MARK: - Initializers

    init(interval: Duration, onFlush: @escaping @MainActor (String, String, [String: String]) -> Void) {
        self.interval = interval
        self.lastFlush = .now - interval
        self.lastTextFlush = .now - Self.maxTextInterval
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
        let now = ContinuousClock.now
        if !flushedText.isEmpty {
            hasFlushedText = true
            lastTextFlush = now
        }
        if !flushedReasoning.isEmpty || !flushedOutput.isEmpty { lastFlush = now }
        onFlush(flushedText, flushedReasoning, flushedOutput)
    }

    private func flushTextNow() {
        guard !text.isEmpty else { return }
        let flushedText = text
        text = ""
        hasFlushedText = true
        let now = ContinuousClock.now
        lastTextFlush = now
        if reasoning.isEmpty && output.isEmpty { lastFlush = now }
        onFlush(flushedText, "", [:])
    }

    func cancel() {
        flushTask?.cancel()
        flushTask = nil
        flushAt = nil
    }

    private func schedule() {
        let now = ContinuousClock.now
        let hasStructural = !reasoning.isEmpty || !output.isEmpty
        let hasText = !text.isEmpty
        let structuralTarget = hasStructural ? lastFlush + interval : nil
        if let structuralTarget, now >= structuralTarget {
            flushNow()
            return
        }
        if hasText, !hasFlushedText || now >= lastTextFlush + Self.maxTextInterval {
            flushTextNow()
            guard hasStructural else {
                flushTask?.cancel()
                flushTask = nil
                flushAt = nil
                return
            }
        }
        let textTarget = text.isEmpty ? nil : lastTextFlush + min(interval, Self.maxTextInterval)
        guard let target = [structuralTarget, textTarget].compactMap(\.self).min() else { return }
        if let flushAt, flushAt <= target { return }
        flushTask?.cancel()
        flushAt = target
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: target, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            self.flushAt = nil
            if (!self.reasoning.isEmpty || !self.output.isEmpty)
                && ContinuousClock.now >= self.lastFlush + self.interval
            {
                self.flushNow()
            } else if !self.text.isEmpty {
                self.flushTextNow()
                self.schedule()
            } else {
                self.schedule()
            }
        }
    }
}
