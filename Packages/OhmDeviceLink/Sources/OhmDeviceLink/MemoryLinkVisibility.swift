/// Checked against the serving Mac's current Space and pairing state.
public struct MemoryLinkVisibility: Sendable {
    public init() {}

    // gdp: law Only peers with approval access see memory: result implies canApprove
    // gdp: law Protected Spaces never leave the host: (privateSpace || locked) implies !result
    // gdp: law Unknown Spaces never leave the host: !known implies !result
    // gdp: law Accessible Spaces are visible: (canApprove && known && !privateSpace && !locked) implies result
    public func permits(canApprove: Bool, known: Bool, privateSpace: Bool, locked: Bool) -> Bool {
        return canApprove && known && !privateSpace && !locked
    }
}
