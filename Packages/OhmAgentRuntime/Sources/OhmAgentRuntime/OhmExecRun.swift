import Foundation
import OhmCore
import Synchronization

/// One run of `ohm exec`: it passes on what the agent says, keeps what the run adds up to, and answers for a person who
/// isn't there. A call that needs one is refused and told as an event, and the agent goes on without it.
public final class OhmExecRun: Sendable {
    // MARK: - Types

    public enum Outcome: String, Sendable, Encodable { case completed, failed, timedOut, interrupted }

    /// What the run comes to, its last line in `--json`. A run cut short keeps what it had used by then.
    public struct Result: Sendable, Encodable {
        private enum CodingKeys: CodingKey {
            case event, outcome, text, message, usage, subagents, totalUsage, approvalsNeeded
        }

        public fileprivate(set) var outcome = Outcome.completed
        public fileprivate(set) var text = ""
        public fileprivate(set) var message: String?
        /// What the agent itself used.
        public fileprivate(set) var usage = HarnessUsage()
        public fileprivate(set) var approvalsNeeded: [AgentApprovalRequest] = []
        /// Whether the agent gave tasks away, which Ohm then knows of.
        public fileprivate(set) var delegates = false
        /// The tasks it gave away, each with what that used.
        public var subagents: [AgentDelegatedTaskStatus] = []

        public var totalUsage: HarnessUsage { .total([usage] + subagents.map(\.usage)) }

        public func encode(to encoder: any Encoder) throws {
            var line = encoder.container(keyedBy: CodingKeys.self)
            try line.encode("result", forKey: .event)
            try line.encode(outcome, forKey: .outcome)
            try line.encode(text, forKey: .text)
            try line.encodeIfPresent(message, forKey: .message)
            try line.encode(usage, forKey: .usage)
            try line.encode(subagents, forKey: .subagents)
            try line.encode(totalUsage, forKey: .totalUsage)
            try line.encode(approvalsNeeded, forKey: .approvalsNeeded)
        }
    }

    // MARK: - Variables

    private let onEvent: @Sendable (HarnessEvent) -> Void
    private let state = Mutex(Result())
    private let (ends, end) = AsyncStream<(Outcome, String)>.makeStream()

    // MARK: - Initializers

    public init(onEvent: @escaping @Sendable (HarnessEvent) -> Void) { self.onEvent = onEvent }

    // MARK: - Actions

    /// What the agent may do in this run, with nobody to ask.
    public func policy(trustDialMode: TrustDialMode, isPrivateSpace: Bool) -> AgentPolicyContext {
        AgentPolicyContext(
            isPrivateSpace: isPrivateSpace, trustDialMode: trustDialMode, isUnattended: true,
            approvalHandler: { [self] approval in
                take(.approvalRequired(approval))
                return false
            })
    }

    /// Ends the run where it is, as when the person presses Control-C. What it came to by then is still told.
    public func interrupt() { end.yield((.interrupted, "Interrupted, and stopped the agent.")) }

    public func run(
        _ request: HarnessRequest, on transport: any HarnessTransport, timeoutSeconds: TimeInterval? = nil
    ) async -> Result {
        let deadline = timeoutSeconds.map { seconds in
            Task {
                try await Task.sleep(for: .seconds(seconds))
                let limit = seconds.formatted(.number.grouping(.never))
                end.yield((.timedOut, "Timed out after \(limit)s and stopped the agent."))
            }
        }
        let events = await transport.start(request: request)
        let stopper = Task {
            for await (outcome, message) in ends {
                state.withLock { ($0.outcome, $0.message) = (outcome, message) }
                await transport.stop()
            }
        }
        for await event in events { take(event) }
        deadline?.cancel()
        stopper.cancel()
        return state.withLock { $0 }
    }

    private func take(_ event: HarnessEvent) {
        state.withLock { result in
            switch event {
            case .textDelta(let text): result.text += text
            case .usage(let usage): result.usage = result.usage.updated(by: usage)
            case .toolCallStarted(let name, _) where name == "delegate_task": result.delegates = true
            case .approvalRequired(let approval): result.approvalsNeeded.append(approval)
            case .completed(let text): if !text.isEmpty { result.text = text }
            case .failed(let message) where result.outcome == .completed:
                (result.outcome, result.message) = (.failed, message)
            default: break
            }
            onEvent(event)
        }
    }
}
