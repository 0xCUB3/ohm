import Foundation

/// One answer an agent offers to its question.
public struct UserQuestionOption: Sendable, Codable, Hashable {
    // MARK: - Variables

    public let label: String
    public let description: String?
    public var isRecommended: Bool { Self.unmarked(label) != nil }
    public var title: String { Self.title(of: label) }

    // MARK: - Initializers

    public init(label: String, description: String? = nil) {
        (self.label, self.description) = (label, description)
    }

    // MARK: - Actions

    public static func title(of label: String) -> String { unmarked(label) ?? label }

    private static func unmarked(_ label: String) -> String? {
        for edge in [String.CompareOptions.anchored, [.anchored, .backwards]] {
            guard let mark = label.range(of: "(recommended)", options: edge.union(.caseInsensitive)) else { continue }
            let rest = label.replacingCharacters(in: mark, with: "").trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }
}

/// One question of an agent, with the answers it offers.
public struct UserQuestionItem: Identifiable, Sendable, Codable, Hashable {
    public let id: String
    public let header: String?
    public let question: String
    public let options: [UserQuestionOption]
    public let isMultiSelect: Bool
    public let allowsOther: Bool

    public init(
        id: String, header: String? = nil, question: String, options: [UserQuestionOption] = [],
        isMultiSelect: Bool = false, allowsOther: Bool = true
    ) {
        (self.id, self.header, self.question, self.options) = (id, header, question, options)
        self.isMultiSelect = isMultiSelect && !options.isEmpty
        self.allowsOther = allowsOther || options.isEmpty
    }
}

/// What an agent asks the person at once, on one card.
public struct UserQuestionRequest: Identifiable, Sendable, Codable, Hashable {
    // MARK: - Types

    public struct Refusal: Error, Equatable, LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    // MARK: - Static Variables

    public static let maxQuestions = 8
    public static let maxOptions = 12

    // MARK: - Variables

    public let requestID: UUID
    public let questions: [UserQuestionItem]
    public var id: UUID { requestID }
    public var text: String {
        questions.map { $0.question.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .joined(separator: "\n")
    }

    // MARK: - Initializers

    public init(requestID: UUID = UUID(), questions: [UserQuestionItem]) {
        (self.requestID, self.questions) = (requestID, questions)
    }

    public init(validating questions: [UserQuestionItem]) throws(Refusal) {
        guard (1...Self.maxQuestions).contains(questions.count) else {
            throw Refusal(message: "Ask 1 to \(Self.maxQuestions) questions at once.")
        }
        var seen: Set<String> = []
        var checked: [UserQuestionItem] = []
        for item in questions {
            guard let question = Self.clean(item.question) else {
                throw Refusal(message: "Every question needs non-empty 'question' text.")
            }
            guard question.count <= 2_000 else {
                throw Refusal(message: "Keep each question within 2000 characters.")
            }
            guard seen.insert(item.id).inserted else {
                throw Refusal(message: "Duplicate question id '\(item.id)'.")
            }
            guard item.options.count <= Self.maxOptions else {
                throw Refusal(message: "Offer at most \(Self.maxOptions) options for '\(item.id)'.")
            }
            var labels: Set<String> = []
            var options: [UserQuestionOption] = []
            for option in item.options {
                guard let label = Self.clean(option.label) else {
                    throw Refusal(message: "Every option of '\(item.id)' needs a non-empty label.")
                }
                guard label.count <= 200 else {
                    throw Refusal(message: "Keep each option label within 200 characters.")
                }
                let description = Self.clean(option.description)
                guard (description?.count ?? 0) <= 600 else {
                    throw Refusal(message: "Keep each option description within 600 characters.")
                }
                if labels.insert(label).inserted { options.append(.init(label: label, description: description)) }
            }
            checked.append(
                UserQuestionItem(
                    id: item.id, header: Self.clean(item.header).map { String($0.prefix(40)) },
                    question: question, options: options, isMultiSelect: item.isMultiSelect,
                    allowsOther: item.allowsOther))
        }
        self.init(questions: checked)
    }

    // MARK: - Actions

    private static func clean(_ text: String?) -> String? {
        let clean = text.map(ApprovalTextSanitizer.sanitize)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean?.isEmpty == false ? clean : nil
    }
}

/// What the person answered to one question.
public struct UserQuestionAnswer: Sendable, Codable, Hashable {
    public let questionID: String
    public let header: String?
    public let question: String
    public let selected: [String]
    public let customText: String?

    public var parts: [String] { selected + [customText].compactMap(\.self) }
    public var formattedAnswer: String { parts.joined(separator: ", ") }
    public var summary: String {
        "\(header ?? question): "
            + (selected.map(UserQuestionOption.title(of:)) + [customText].compactMap(\.self)).joined(separator: ", ")
    }

    public init(questionID: String, header: String?, question: String, selected: [String], customText: String? = nil) {
        (self.questionID, self.header, self.question) = (questionID, header, question)
        (self.selected, self.customText) = (selected, customText)
    }
}

/// How the person left a card of questions.
public struct UserQuestionResponse: Sendable, Codable, Hashable {
    public static let cancelled = UserQuestionResponse(submitted: false, answers: [])

    public let submitted: Bool
    public let answers: [UserQuestionAnswer]

    public init(submitted: Bool, answers: [UserQuestionAnswer]) {
        (self.submitted, self.answers) = (submitted, answers)
    }
}
