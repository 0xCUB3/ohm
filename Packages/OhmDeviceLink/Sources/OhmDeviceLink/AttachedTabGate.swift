/// Which tabs a device tells a chat on a linked Mac of, and which device that Mac may take them from and reach them on.
/// Checked against the device's present Space and pairing state, on both sides.
public struct AttachedTabGate: Sendable {
    public init() {}

    // gdp: law Only web pages are offered: result implies isWeb
    // gdp: law Unknown tabs are never offered: !known implies !result
    // gdp: law Private and locked Spaces never leave their device: (privateSpace || locked) implies !result
    // gdp: law Open pages are offered: (isWeb && known && !privateSpace && !locked) implies result
    public func offers(isWeb: Bool, known: Bool, privateSpace: Bool, locked: Bool) -> Bool {
        return isWeb && known && !privateSpace && !locked
    }

    // gdp: law Only a linked device hands off attached tabs: result implies linked
    // gdp: law Without approval access no attached tabs are accepted: !canApprove implies !result
    // gdp: law A linked device with approval access hands off attached tabs: (linked && canApprove) implies result
    public func accepts(linked: Bool, canApprove: Bool) -> Bool {
        return linked && canApprove
    }

    // gdp: law Only a linked device is reached: result implies linked
    // gdp: law Only a Mac is reached: result implies isMac
    // gdp: law Without approval access nothing is reached: !canApprove implies !result
    // gdp: law A linked Mac with access is reached: (linked && isMac && canApprove) implies result
    public func reaches(linked: Bool, isMac: Bool, canApprove: Bool) -> Bool {
        return linked && isMac && canApprove
    }
}
