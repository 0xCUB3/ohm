import Foundation
import OhmCore

/// Puts an agent's questions to the person and waits for what they answer.
public typealias UserQuestionHandler = @Sendable (UserQuestionRequest) async -> UserQuestionResponse

/// Reads questions as every agent writes them: Ohm's `ask_question`, Codex's `requestUserInput` and Claude Code's
/// `AskUserQuestion`.
extension UserQuestionRequest {
    // MARK: - Static Variables

    private static let toolNames: Set<String> = [AgentToolCatalog.askQuestionToolName, "askuserquestion"]

    // MARK: - Initializers

    /// The arguments of `ask_question`. One question may come without the array around it.
    init(toolArguments: [String: Any]) throws(Refusal) {
        try self.init(questions: toolArguments["questions"] ?? [toolArguments])
    }

    /// `idKey` names what an agent tells its questions apart by. One without an ID gets one.
    init(questions raw: Any?, idKey: String = "id") throws(Refusal) {
        let questions = raw as? [[String: Any]] ?? []
        let named = Set(questions.compactMap { $0[idKey] as? String })
        var nextID = 0
        func makeID() -> String {
            repeat { nextID += 1 } while named.contains("q\(nextID)")
            return "q\(nextID)"
        }
        try self.init(
            validating: questions.map { question in
                UserQuestionItem(
                    id: (question[idKey] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? makeID(),
                    header: question["header"] as? String, question: question["question"] as? String ?? "",
                    options: (question["options"] as? [Any] ?? []).map(Self.option),
                    isMultiSelect: Self.flag(
                        ["multiSelect", "is_multi_select", "isMultiSelect", "multi_select"], in: question) ?? false,
                    allowsOther: Self.flag(["allowsOther", "allows_other", "isOther"], in: question) ?? true)
            })
    }

    // MARK: - Actions

    static func isAsked(by tool: String) -> Bool { toolNames.contains(tool.lowercased()) }

    private static func option(_ raw: Any) -> UserQuestionOption {
        let option = raw as? [String: Any]
        return UserQuestionOption(
            label: raw as? String ?? option?["label"] as? String ?? "", description: option?["description"] as? String)
    }

    private static func flag(_ keys: [String], in question: [String: Any]) -> Bool? {
        keys.lazy.compactMap { question[$0] as? Bool }.first
    }
}

/// Tells each agent what the person answered in the form it takes.
extension UserQuestionResponse {
    // MARK: - Variables

    /// What `ask_question` returns.
    var toolResult: [String: Any] {
        guard submitted else { return ["submitted": false, "cancelled": true] }
        return [
            "submitted": true,
            "answers": answers.map { answer in
                var result: [String: Any] = [
                    "id": answer.questionID, "question": answer.question, "selected": answer.selected,
                    "answer": answer.formattedAnswer,
                ]
                if let header = answer.header { result["header"] = header }
                if let words = answer.customText { result["customText"] = words }
                return result
            },
        ]
    }

    /// Codex's `ToolRequestUserInputResponse`, which has no way to say no but to answer nothing.
    var codexResult: [String: Any] {
        ["answers": Dictionary(answers.map { ($0.questionID, ["answers": $0.parts]) }, uniquingKeysWith: { $1 })]
    }

    /// Claude Code's answers, by the words of its questions, which are the IDs it was given.
    var claudeAnswers: [String: String] {
        Dictionary(answers.map { ($0.questionID, $0.formattedAnswer) }, uniquingKeysWith: { $1 })
    }

    // MARK: - Actions

    /// The answers a finished call tells of, one a line: what `ask_question` returned, or the details Claude Code adds.
    static func summary(ofResult text: String?, details: [String: Any]?) -> String? {
        let answers: [UserQuestionAnswer]
        if let given = details?["answers"] as? [String: String] {
            answers = (details?["questions"] as? [[String: Any]] ?? []).compactMap { question in
                guard let words = question["question"] as? String, let answer = given[words] else { return nil }
                return UserQuestionAnswer(
                    questionID: words, header: question["header"] as? String, question: words, selected: [answer])
            }
        } else {
            let result = text.flatMap(OhmJSON.parseObject)
            answers = (result?["answers"] as? [[String: Any]] ?? []).compactMap { answer in
                guard let question = answer["question"] as? String else { return nil }
                return UserQuestionAnswer(
                    questionID: "", header: answer["header"] as? String, question: question,
                    selected: answer["selected"] as? [String] ?? [], customText: answer["customText"] as? String)
            }
        }
        return answers.isEmpty ? nil : answers.map(\.summary).joined(separator: "\n")
    }
}
