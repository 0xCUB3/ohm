import Foundation

/// What an agent may do with its own tools in the folder of its chat. Whoever picks a folder says yes to working there,
/// so the agent runs in it, reads it and follows its rules file in every mode.
///
/// - Read only changes nothing, and asks nothing.
/// - Ask waits once before the first change or command, until the person allows it for the chat or for good.
/// - Full Access asks nothing.
///
/// A chat without a folder works from the home folder in Full Access. In any other mode, and in a private Space, the
/// agent has no tools of its own. Nothing a file or a page says is an input.
public struct AgentFolderGate: Sendable, Equatable {
    public private(set) var isPrivateSpace = false
    public private(set) var hasFolder = false
    public private(set) var isReadOnly = false
    public private(set) var hasFullAccess = false
    /// The person lets agents edit files and run commands in every chat's folder.
    public private(set) var editsFreely = false
    /// The person let this chat's agent do so in this folder.
    public private(set) var isAllowedInChat = false
    public private(set) var reads = false
    public private(set) var changes = false
    public private(set) var asks = false

    public init() {}

    // gdp: law A chosen folder is read in every mode: (hasFolder && !isPrivateSpace) implies reads
    // gdp: law Without a folder nothing on this Mac is read, changed or asked about: !hasFolder implies (!reads && !changes && !asks)
    // gdp: law A private Space's agent has no folder: isPrivateSpace implies (!reads && !changes && !asks)
    // gdp: law Read only changes nothing and asks nothing: isReadOnly implies (!changes && !asks)
    // gdp: law Nothing changes without the person's yes: changes implies (hasFullAccess || editsFreely || isAllowedInChat)
    // gdp: law One yes is enough: asks implies (!hasFullAccess && !editsFreely && !isAllowedInChat)
    // gdp: law What waits hasn't changed anything: asks implies !changes
    // gdp: law Full Access works in the folder: (hasFullAccess && hasFolder && !isPrivateSpace && !isReadOnly) implies changes

    /// Weighs one chat's folder. Nothing carries over from the last one.
    public mutating func propose(
        isPrivateSpace: Bool, hasFolder: Bool, isReadOnly: Bool, hasFullAccess: Bool, editsFreely: Bool,
        isAllowedInChat: Bool
    ) {
        self.isPrivateSpace = isPrivateSpace
        self.hasFolder = hasFolder
        self.isReadOnly = isReadOnly
        self.hasFullAccess = hasFullAccess
        self.editsFreely = editsFreely
        self.isAllowedInChat = isAllowedInChat
        if isPrivateSpace || !hasFolder {
            reads = false
            changes = false
            asks = false
        } else if isReadOnly {
            reads = true
            changes = false
            asks = false
        } else if hasFullAccess || editsFreely || isAllowedInChat {
            reads = true
            changes = true
            asks = false
        } else {
            reads = true
            changes = false
            asks = true
        }
    }
}
