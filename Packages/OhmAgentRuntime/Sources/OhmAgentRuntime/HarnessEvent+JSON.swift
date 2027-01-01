import Foundation
import OhmCore

/// How `ohm exec --json` prints an event: one object whose `event` names it, beside what it says.
extension HarnessEvent: Encodable {
    // MARK: - Types

    private enum CodingKeys: CodingKey {
        case event, text, model, name, callID, kind, target, count, intent, isError, failure, work, approval, usage,
            message
    }

    // MARK: - Variables

    private var fields: [CodingKeys: (any Encodable)?] {
        switch self {
        case .textDelta(let text): [.event: "textDelta", .text: text]
        case .reasoningDelta(let text): [.event: "reasoningDelta", .text: text]
        case .modelResolved(let model): [.event: "modelResolved", .model: model]
        case .toolCallStarted(let name, let id): [.event: "toolCallStarted", .name: name, .callID: id]
        case .toolCallDetail(let id, let kind, let target, let count, let intent):
            [.event: "toolCallDetail", .callID: id, .kind: kind, .target: target, .count: count, .intent: intent]
        case .toolCallFinished(let name, let id, let isError, let failure):
            [.event: "toolCallFinished", .name: name, .callID: id, .isError: isError, .failure: failure]
        case .toolCallWork(let id, let work): [.event: "toolCallWork", .callID: id, .work: work]
        case .toolCallOutput(let id, let text): [.event: "toolCallOutput", .callID: id, .text: text]
        case .approvalRequired(let approval): [.event: "approvalRequired", .approval: approval]
        case .usage(let usage): [.event: "usage", .usage: usage]
        case .completed(let text): [.event: "completed", .text: text]
        case .failed(let message): [.event: "failed", .message: message]
        }
    }

    // MARK: - Actions

    public func encode(to encoder: any Encoder) throws {
        var line = encoder.container(keyedBy: CodingKeys.self)
        for (key, value) in fields { if let value { try line.encode(value, forKey: key) } }
    }
}
