import SwiftUI

/// How a run stands, in the symbols and colors the chat list uses.
struct AgentActivityPhase: Sendable {
    // MARK: - Static Variables

    static let working = AgentActivityPhase(
        title: "Working", sentence: "Working", symbol: "sparkles", tint: Color("AccentColor"))
    static let waiting = AgentActivityPhase(
        title: "Waiting…", sentence: "Waiting…", symbol: "hourglass", tint: Color("AccentColor"))
    static let needsYou = AgentActivityPhase(
        title: "Needs input", sentence: "Needs your answer to go on.", brief: "Input",
        symbol: "exclamationmark.circle.fill", tint: .orange)
    static let finished = AgentActivityPhase(
        title: "Done", sentence: "Done", brief: "Done", symbol: "checkmark.circle.fill", tint: .green)
    static let failed = AgentActivityPhase(
        title: "Failed", sentence: "Couldn’t finish.", brief: "Failed", symbol: "exclamationmark.triangle.fill",
        tint: .red)
    static let offline = AgentActivityPhase(
        title: "Offline", sentence: "Offline", brief: "Offline", symbol: "wifi.slash", tint: .secondary)

    // MARK: - Variables

    let title: LocalizedStringResource
    /// What a run says that has no words of its own.
    let sentence: LocalizedStringResource
    /// What stands in the Dynamic Island in place of a time that runs.
    var brief: LocalizedStringResource?
    let symbol: String
    let tint: Color

    // MARK: - Actions

    static func of(_ run: AgentRun) -> AgentActivityPhase {
        switch run.state {
        case .running: run.isWaiting ? waiting : working
        case .needsYou: needsYou
        case .finished: finished
        case .failed: failed
        case .unreachable: offline
        }
    }
}
