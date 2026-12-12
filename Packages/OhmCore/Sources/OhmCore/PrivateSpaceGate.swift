import Foundation

/// Privacy and lock state machine governing Private Space exposure, persistence, draft saving,
/// and the transient Peek overlay that `BrowserStore` only shows while `peekOpen` holds.
public struct PrivateSpaceGate: Sendable, Equatable, Codable {
    public var isPrivate: Bool = false
    public var isLocked: Bool = false
    public var exposed: Bool = false
    public var persisted: Bool = false
    public var draftSaved: Bool = false
    public var peekOpen: Bool = false

    public init() {}

    // gdp: law locked private space never exposes content: isLocked implies !exposed
    // gdp: law private state is never persisted: isPrivate implies !persisted
    // gdp: law private drafts are never saved: isPrivate implies !draftSaved
    // gdp: law locked space never shows a peek overlay: isLocked implies !peekOpen
    // gdp: law private peek only shows over exposed content: (isPrivate and peekOpen) implies exposed

    public mutating func attemptSaveDraft() {
        if !isPrivate {
            draftSaved = true
        }
    }

    public mutating func attemptPersist() {
        if !isPrivate {
            persisted = true
        }
    }

    public mutating func closePeek() {
        peekOpen = false
    }

    public mutating func openPeek() {
        peekOpen = !isLocked
    }

    // gdp: law resign active hides exposed content and locks a private space with its peek: !exposed and (isPrivate implies (isLocked and !peekOpen))
    public mutating func resignActive() {
        if isPrivate {
            isLocked = true
            peekOpen = false
        }
        exposed = false
    }

    public mutating func authenticateUnlock() {
        isLocked = false
        exposed = true
    }

    // gdp: law switching spaces always closes the peek overlay: peekOpen == false
    public mutating func selectSpace(privateSpace: Bool) {
        isPrivate = privateSpace
        peekOpen = false
        if privateSpace {
            isLocked = true
            exposed = false
            persisted = false
            draftSaved = false
        } else {
            isLocked = false
            exposed = true
        }
    }
}
