import Foundation

/// Asks a Mac for the next piece of a picture, video or sound that a reply of one of its chats shows.
public struct ChatFileRequest: Codable, Sendable, Equatable {
    public let sessionID: UUID
    public let path: String
    /// How many pixels a picture's longer side needs at most, or nil for the file as it is.
    public let pixels: Int?
    /// How much of the file the device has, and when that version of it was made.
    public var offset = 0
    public var modified: Int?

    public init(sessionID: UUID, path: String, pixels: Int? = nil) {
        self.sessionID = sessionID
        self.path = path
        self.pixels = pixels
    }
}

/// A piece of such a file. One that starts at 0 begins a new version, and one that reaches `size` is the last.
public struct ChatFilePiece: Codable, Sendable, Equatable {
    /// When the file was last changed, in nanoseconds since 1970.
    public let modified: Int
    public let size: Int
    public let offset: Int
    public let data: Data

    public init(modified: Int, size: Int, offset: Int, data: Data) {
        self.modified = modified
        self.size = size
        self.offset = offset
        self.data = data
    }
}
