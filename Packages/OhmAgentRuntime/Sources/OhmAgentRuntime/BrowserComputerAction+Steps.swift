import Foundation

/// Several actions in one call, all in the same app.
extension BrowserComputerAction {
    // MARK: - Static Variables

    static let maximumSteps = 200

    // MARK: - Actions - Steps

    /// The steps of `value`, each checked as the action it is and for the app the call names, whatever a step says.
    static func validatedSteps(_ value: JSONValue?, of call: [String: JSONValue]) throws -> [JSONValue] {
        let steps = value?.arrayValue ?? []
        guard !steps.isEmpty, steps.count <= maximumSteps else {
            throw AgentDispatchError.invalidArguments("computer steps: needs `steps`, 1 to \(maximumSteps) of them")
        }
        let targetNames = ["app", "bundleId", "pid", "windowId"]
        let target = call.filter { targetNames.contains($0.key) }
        return try steps.map { step in
            guard case .object(let given) = step, let action = Self.step(given),
                [.click, .type, .key, .tree].contains(action)
            else {
                throw AgentDispatchError.invalidArguments(
                    "computer steps: each step needs an `action` of click, type, key or tree")
            }
            var arguments = try action.validatedArguments(
                given.filter { !targetNames.contains($0.key) }.merging(target) { $1 })
            arguments["action"] = .string(action.rawValue)
            return .object(arguments)
        }
    }

    /// The checked steps of a call, as the actions they are.
    static func steps(in call: [String: JSONValue]) -> [(action: BrowserComputerAction, arguments: [String: JSONValue])]
    {
        (call["steps"]?.arrayValue ?? []).compactMap { step in
            guard case .object(var arguments) = step, let action = Self.step(arguments) else { return nil }
            arguments["action"] = nil
            return (action, arguments)
        }
    }

    /// What a call types: its text, or each step's and all of theirs in a row, which can say what none says alone.
    static func texts(typedBy call: [String: JSONValue]) -> [String] {
        let texts = ([call] + steps(in: call).map(\.arguments)).compactMap { $0["text"]?.stringValue }
        return texts.count > 1 ? texts + [texts.joined()] : texts
    }

    /// Every step in words, one to a line, for the person to read before they allow them.
    static func stepSummary(_ call: [String: JSONValue]) -> String {
        steps(in: call).enumerated().map { "\($0 + 1). \($1.action.approvalSummary($1.arguments))" }
            .joined(separator: "\n")
    }

    /// The action a step names.
    static func step(_ arguments: [String: JSONValue]) -> BrowserComputerAction? {
        arguments["action"]?.stringValue.flatMap { BrowserComputerAction(rawValue: $0.lowercased()) }
    }
}
