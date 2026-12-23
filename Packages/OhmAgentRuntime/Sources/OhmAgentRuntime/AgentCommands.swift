import Foundation
import OhmCore

/// What an ACP agent's own commands say about it, for the agents that have such commands. The others say how they are
/// signed in and which models they have only once a chat runs.
struct AgentCommands: Sendable {
    // MARK: - Types

    /// A command, and how to read what it prints.
    struct Question<Answer>: Sendable {
        let arguments: [String]
        let read: @Sendable (_ exitCode: Int32, _ output: String) -> Answer
    }

    typealias SignIn = (status: HarnessAuthStatus, detail: String?)

    // MARK: - Static Variables

    static let byAgent: [String: AgentCommands] = [
        // The IDE installs an `antigravity` of its own, which answers `--version` too but runs no agent.
        "antigravity": AgentCommands(
            runsAgent: Question(arguments: ["acp", "--help"]) { $0 == 0 && $1.contains("ACP") }),
        "kiro": AgentCommands(
            signIn: Question(arguments: ["whoami", "--format", "json"]) { exitCode, output in
                if exitCode == 0 { return (.authenticated, nil) }
                return (output.contains("\"account\":null") ? .unauthenticated : .unknown, nil)
            },
            models: Question(arguments: ["chat", "--list-models", "--format", "json"]) { _, output in
                let answer = object(in: output)
                let models = (answer?["models"] as? [[String: Any]] ?? []).compactMap { model in
                    (model["model_id"] as? String).map {
                        HarnessListedModel(id: $0, name: model["model_name"] as? String ?? $0, summary: "")
                    }
                }
                let first = answer?["default_model"] as? String
                return models.filter { $0.id == first } + models.filter { $0.id != first }
            }),
        "fx": AgentCommands(
            signIn: Question(arguments: ["status", "--json"]) { _, output in
                guard let account = object(in: output)?["auth"] as? String else { return (.unknown, nil) }
                return account == "missing" ? (.unauthenticated, nil) : (.authenticated, account)
            },
            models: Question(arguments: ["models", "--json"]) { _, output in
                let answer = object(in: output)
                let details = answer?["models"] as? [[String: Any]] ?? []
                return (answer?["ids"] as? [String] ?? []).map { id in
                    let model = details.first { $0["id"] as? String == id }
                    return HarnessListedModel(
                        id: id, name: model?["name"] as? String ?? id, summary: "",
                        efforts: model?["efforts"] as? [String] ?? [])
                }
            }),
        "opencode": AgentCommands(
            models: Question(arguments: ["models"]) { exitCode, output in
                guard exitCode == 0 else { return [] }
                return output.split(whereSeparator: \.isNewline).map(String.init)
                    .filter { $0.wholeMatch(of: /[\w.\-]+\/\S+/) != nil }
                    .map { HarnessListedModel(id: $0, name: $0, summary: "") }
            }),
    ]

    // MARK: - Variables

    /// Whether the program Ohm found is the agent at all.
    var runsAgent: Question<Bool>?
    var signIn: Question<SignIn>?
    var models: Question<[HarnessListedModel]>?

    // MARK: - Helpers

    /// The JSON object an answer holds, whatever is printed around it.
    private static func object(in output: String) -> [String: Any]? {
        if let line = output.split(whereSeparator: \.isNewline).lazy.compactMap({ OhmJSON.parseObject(String($0)) })
            .first
        {
            return line
        }
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else {
            return nil
        }
        return OhmJSON.parseObject(String(output[start...end]))
    }
}
