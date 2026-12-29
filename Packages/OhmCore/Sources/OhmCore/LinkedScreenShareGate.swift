/// The host supplies fresh facts at each boundary. No authorization survives a lost session.
public struct LinkedScreenShareGate: Sendable {
    // MARK: - Initializers

    public init() {}

    // MARK: - Actions - Authorization

    // gdp: law Sharing requires explicit independent permission: result implies (paired && approved && permitted)
    // gdp: law Sharing requires live consent and ownership: result implies (current && consent && sameOwner)
    // gdp: law Protected or missing targets cannot stream: !eligible implies !result
    // gdp: law Eligible approved owners can share: (paired && approved && permitted && current && consent && sameOwner && eligible) implies result
    public func allowsFrame(
        paired: Bool, approved: Bool, permitted: Bool, current: Bool, consent: Bool, sameOwner: Bool, eligible: Bool
    ) -> Bool {
        return paired && approved && permitted && current && consent && sameOwner && eligible
    }

    // gdp: law Switching requires a fresh catalog and matching owner: result implies (authorized && sameCatalog && fresh)
    // gdp: law Forged or reassigned handles fail closed: result implies (listed && sameProcess)
    public func allowsSelection(
        authorized: Bool, sameCatalog: Bool, fresh: Bool, listed: Bool, sameProcess: Bool
    ) -> Bool {
        return authorized && sameCatalog && fresh && listed && sameProcess
    }

    // gdp: law Viewing cannot inject input: result implies (authorized && control && authenticated)
    // gdp: law Stale or displaced input is rejected: result implies (sameStream && sameGeneration)
    public func allowsInput(
        authorized: Bool, control: Bool, authenticated: Bool, sameStream: Bool, sameGeneration: Bool
    ) -> Bool {
        return authorized && control && authenticated && sameStream && sameGeneration
    }
}
