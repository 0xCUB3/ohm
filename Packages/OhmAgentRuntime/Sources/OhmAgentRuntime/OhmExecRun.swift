import Foundation
import OhmCore
import Synchronization

/// One run of `ohm exec`: it passes on what the agent says, keeps what the run adds up to, and answers for a person who
/// isn't there. A call that needs one is refused and told as an event, and the agent goes on without it.
public final class OhmExecRun: Sendable {
    // MARK: - Types

    public enum Outcome: String, Sendable { case completed, failed, timedOut, interrupted }

    /// What the run comes to, its last line in `--json`. A run cut short keeps what it had used by then.
    public struct Result: Sendable {
        public fileprivate(set) var outcome = Outcome.completed
        public fileprivate(set) var text = ""
        public fileprivate(set) var message: String?
        /// What the agent itself used.
        public fileprivate(set) var usage: HarnessUsage = [:]
        public fileprivate(set) var approvalsNeeded: [AgentApprovalRequest] = []
        /// Whether the agent may have given tasks away, also by a call in `tool_call`, which Ohm then knows of.
        fileprivate var mayDelegate = false
        /// The tasks it gave away, each with what that used. Nil when Ohm no longer says.
        public private(set) var subagents: [AgentDelegatedTaskStatus]? = []

        /// What all of them used, or nil while what the tasks used is unknown.
        public var totalUsage: HarnessUsage? { subagents.map { .total([usage] + $0.map(\.usage)) } }

        /// Asks Ohm what became of the tasks `run` gave away. Asking about the run itself ends what of it still goes on.
        public mutating func addSubagents(of run: MCPAgentRun, target: OhmLiveTarget) {
            guard mayDelegate else { return }
            var target = target
            target.run = run
            var live = OhmSocketClient(target: target, timeoutSeconds: 10)
            live.waitsForPerson = false
            let reply = try? live.callTool("task_status", arguments: ["taskId": run.id.uuidString])
            let status = reply.flatMap {
                try? JSONDecoder().decode(AgentDelegatedTaskStatus.self, from: Data($0.utf8))
            }
            subagents = status?.tasks
        }

        public var json: [String: Any] {
            var line: [String: Any] = [
                "event": "result", "outcome": outcome.rawValue, "text": text, "usage": OhmJSON.object(usage),
                "subagents": OhmJSON.object(subagents), "totalUsage": OhmJSON.object(totalUsage),
                "approvalsNeeded": OhmJSON.object(approvalsNeeded),
            ]
            line["message"] = message
            return line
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
        end.finish()
        // An agent told to stop may be slow to, and is gone before the run tells what it came to.
        await stopper.value
        return state.withLock { $0 }
    }

    private func take(_ event: HarnessEvent) {
        state.withLock { result in
            switch event {
            case .textDelta(let text): result.text += text
            case .usage(let usage): result.usage = usage
            case .toolCallStarted("delegate_task", _), .toolCallStarted(AgentToolCatalog.toolCallToolName, _):
                result.mayDelegate = true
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

/// What `ohm exec` tells Ohm of its run. The tasks its agent gives away then belong to a chat in the same folder, which
/// may do no more than the run may.
public struct MCPAgentRun: Codable, Sendable, Hashable {
    // MARK: - Variables

    public let id: UUID
    public let title: String
    public let trustDialMode: TrustDialMode
    public let providerID: String
    public let modelID: String?
    public let effortID: String?
    public let folder: String?
    public let skillFolders: [String]

    // MARK: - Initializers

    public init(title: String, providerID: String, effortID: String?, request: HarnessRequest) {
        (id, self.title, trustDialMode) = (request.sessionID, title, request.policyContext.trustDialMode)
        (self.providerID, modelID, self.effortID) = (providerID, request.model, effortID)
        (folder, skillFolders) = (request.workingDirectory?.path, request.skillFolders.map(\.path))
    }

    /// The run `text` describes, as `argument` wrote it.
    init?(argument text: String) {
        guard let run = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
        self = run
    }

    // MARK: - Actions

    /// The run in one argument of `ohm mcp`, or one field of its greeting.
    public var argument: String { OhmJSON.string(OhmJSON.object(self)) }
}
