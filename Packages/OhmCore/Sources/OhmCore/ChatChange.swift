import Foundation

/// What a person did to a chat on another device than the Mac that runs it, for that Mac to do too. Nil leaves
/// that part of the chat as it is.
public struct ChatChange: Codable, Sendable, Hashable {
    // MARK: - Variables

    public var title: String?
    public var isPinned: Bool?
    public var isSettled: Bool?
    public var isUnread: Bool?
    public var isDeleted: Bool?
    /// The Space the person moved it to.
    public var spaceID: UUID?

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    /// What is left to tell once a Mac took `sent`: what the person changed again meanwhile, or nil.
    public func left(after sent: ChatChange) -> ChatChange? {
        var left = self
        if title == sent.title { left.title = nil }
        if isPinned == sent.isPinned { left.isPinned = nil }
        if isSettled == sent.isSettled { left.isSettled = nil }
        if isUnread == sent.isUnread { left.isUnread = nil }
        if isDeleted == sent.isDeleted { left.isDeleted = nil }
        if spaceID == sent.spaceID { left.spaceID = nil }
        return left == ChatChange() ? nil : left
    }
}
