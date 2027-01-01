import Foundation
import OhmCore
import Synchronization

/// One run of `ohm exec`: it passes on what the agent says, keeps what the run adds up to, and answers for a person who
/// isn't there. A call that needs one is refused and told as an event, and the agent goes on without it.
public final class OhmExecRun: Sendable {
    // MARK: - Types

    public enum Outcome: String, Sendable, Encodable { case completed, failed, timedOut }

    /// What the run comes to, its last line in `--json`. A run cut short keeps what it had used by then.
    public struct Result: Sendable, Encodable {
        private let event = "result"
        public fileprivate(set) var outcome = Outcome.completed
        public fileprivate(set) var text = ""
        public fileprivate(set) var message: String?
        public fileprivate(set) var usage: HarnessUsage?
        public fileprivate(set) var approvalsNeeded: [AgentApprovalRequest] = []
    }

    // MARK: - Variables

    private let onEvent: @Sendable (HarnessEvent) -> Void
    private let state = Mutex(Result())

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

    public func run(
        _ request: HarnessRequest, on transport: any HarnessTransport, timeoutSeconds: TimeInterval? = nil
    ) async -> Result {
        let deadline = timeoutSeconds.map { seconds in
            Task {
                try await Task.sleep(for: .seconds(seconds))
                state.withLock { result in
                    result.outcome = .timedOut
                    let limit = seconds.formatted(.number.grouping(.never))
                    result.message = "Timed out after \(limit)s and stopped the agent."
                }
                await transport.stop()
            }
        }
        for await event in await transport.start(request: request) { take(event) }
        deadline?.cancel()
        return state.withLock { $0 }
    }

    private func take(_ event: HarnessEvent) {
        state.withLock { result in
            switch event {
            case .textDelta(let text): result.text += text
            case .usage(let usage): result.usage = usage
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
