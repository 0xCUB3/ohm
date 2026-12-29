import Foundation
import Synchronization
/// Bounds an agent call by active time, pausing while waiting for the person or a chosen long wait.
public final class AgentToolDeadline: Sendable {
    public struct TimedOut: LocalizedError {
        public var errorDescription: String? { "The browser didn’t answer in time." }
    }
    @TaskLocal public static var current: AgentToolDeadline?
    private let state: Mutex<(left: Duration, started: ContinuousClock.Instant, pauses: Int)>
    init(limit: Duration) { state = Mutex((max(.zero, limit), .now, 0)) }
    public static func run<Value: Sendable>(
        limit: Duration, _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        guard let value = try await race(AgentToolDeadline(limit: limit), bind: true, work) else { throw TimedOut() }
        return value
    }
    public func pause() {
        state.withLock {
            if $0.pauses == 0 { $0.left -= $0.started.duration(to: .now) }
            $0.pauses += 1
        }
    }
    public func resume() {
        state.withLock {
            if $0.pauses > 0 {
                $0.pauses -= 1
                if $0.pauses == 0 { $0.started = .now }
            }
        }
    }
    fileprivate static func race<Value: Sendable>(
        _ clock: AgentToolDeadline, bind: Bool = false, _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value? {
        try Task.checkCancellation()
        let slot = Mutex<(CheckedContinuation<Value?, any Error>?, Result<Value?, any Error>?)>((nil, nil))
        let finish: @Sendable (Result<Value?, any Error>) -> Void = { result in
            slot.withLock { s -> CheckedContinuation<Value?, any Error>? in
                guard s.1 == nil else { return nil }
                s.1 = result
                defer { s.0 = nil }
                return s.0
            }?.resume(with: result)
        }
        let task = Task {
            do {
                finish(.success(try await Self.$current.withValue(bind ? clock : current) { try await work() }))
            } catch { finish(.failure(error)) }
        }
        let timer = Task {
            while !Task.isCancelled {
                let delay = clock.state.withLock {
                    $0.pauses > 0 ? .milliseconds(100) : max(.zero, $0.left - $0.started.duration(to: .now))
                }
                if delay == .zero {
                    finish(.success(nil))
                    return task.cancel()
                }
                if (try? await Task.sleep(for: delay)) == nil { return }
            }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Value?, any Error>) in
                slot.withLock { s -> Result<Value?, any Error>? in
                    if s.1 == nil { s.0 = c }
                    return s.1
                }.map { c.resume(with: $0) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
            timer.cancel()
            task.cancel()
        }
    }
}
extension Duration {
    public func wait<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value? {
        self > .zero ? try await AgentToolDeadline.race(AgentToolDeadline(limit: self), work) : nil
    }
}
