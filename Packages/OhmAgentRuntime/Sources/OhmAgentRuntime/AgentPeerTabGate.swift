/// Whether a chat's call goes to a tab the person attached from another Mac. Checked for every call, and again once the
/// answer is here.
public struct AgentPeerTabGate: Sendable {
    public init() {}

    // gdp: law Only attached tabs are reached: result implies attached
    // gdp: law Only the tools another Mac serves go there: result implies served
    // gdp: law A Private chat reaches no other Mac: privateChat implies !result
    // gdp: law A tab taken out of the chat stays out: takenOut implies !result
    // gdp: law An attached tab is reached: (attached && served && !privateChat && !takenOut) implies result
    public func routes(attached: Bool, served: Bool, privateChat: Bool, takenOut: Bool) -> Bool {
        return attached && served && !privateChat && !takenOut
    }
}
