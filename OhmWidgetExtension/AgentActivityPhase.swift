import SwiftUI

/// How a run stands, in the symbols and colors the chat list uses.
struct AgentActivityPhase: Sendable {
    // MARK: - Static Variables

    static let working = AgentActivityPhase(
        title: "Working", sentence: "Working", symbol: "sparkles", tint: Color("AccentColor"))
    static let waiting = AgentActivityPhase(
        title: "Waiting…", sentence: "Waiting…", brief: "Waiting", symbol: "hourglass", tint: .secondary)
    static let needsYou = AgentActivityPhase(
        title: "Needs input", sentence: "Needs your answer to go on.", brief: "Needs you",
        symbol: "exclamationmark.circle.fill", tint: .orange)
    static let finished = AgentActivityPhase(
        title: "Done", sentence: "Done", brief: "Done", symbol: "checkmark.circle.fill", tint: .green)
    static let stopped = AgentActivityPhase(
        title: "Stopped", sentence: "Stopped", brief: "Stopped", symbol: "stop.circle.fill", tint: .secondary)
    static let failed = AgentActivityPhase(
        title: "Failed", sentence: "Couldn’t finish.", brief: "Failed", symbol: "exclamationmark.triangle.fill",
        tint: .red)
    static let offline = AgentActivityPhase(
        title: "Offline", sentence: "Offline", brief: "Offline", symbol: "wifi.slash", tint: .secondary)

    /// At work when last heard of, too long ago to say that it still is.
    static let quiet = AgentActivityPhase(
        title: "No recent update", sentence: "No recent update", brief: "No update",
        symbol: "clock.badge.questionmark", tint: .secondary)

    // MARK: - Variables

    let title: LocalizedStringResource
    /// What a run says that has no words of its own.
    let sentence: LocalizedStringResource
    /// What stands in the Dynamic Island in place of a time that runs.
    var brief: LocalizedStringResource?
    let symbol: String
    let tint: Color

    // MARK: - Actions

    static func of(_ run: AgentRun, isStale: Bool) -> AgentActivityPhase {
        switch run.state {
        case .running where isStale: quiet
        case .running: run.isWaiting ? waiting : working
        case .needsYou: needsYou
        case .finished: run.isStopped == true ? stopped : finished
        case .failed: failed
        case .unreachable: offline
        }
    }
}
