import Foundation

/// An agent asking to do what `summary` says, on `site` unless that is empty,
/// as the person is asked.
struct BrowserAgentAction: Equatable, Sendable {
    let agentName: String
    let summary: String
    /// Words the person reads whole before they answer.
    var text: String?
    let site: String
    let isUndoable: Bool
    /// Whether the agent waits for the person to do it on the page, rather than for a yes.
    var isThePersons = false
}

/// How the person answered an agent's question: no, yes this once, or yes
/// from now on.
struct BrowserAgentAnswer: Equatable, Sendable {
    static let declined = Self(allows: false, lasts: false)
    static let once = Self(allows: true, lasts: false)
    static let always = Self(allows: true, lasts: true)

    let allows: Bool
    /// The agent may do it again without asking.
    let lasts: Bool
}
