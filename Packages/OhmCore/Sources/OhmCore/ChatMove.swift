import Foundation

/// A folder on its way to another Mac with a chat that works in it. A Git bundle beside it holds the work: the commits
/// no remote has, or all of them, and `snapshot`, a commit on top that holds every file as it is now.
public struct MovedFolder: Codable, Sendable, Equatable {
    /// What a Git checkout has besides its files.
    public struct Checkout: Codable, Sendable, Equatable {
        /// Nil when none is checked out.
        public var branch: String?
        /// The last commit of the person's own.
        public var tip: String
        /// A commit on top of `tip` that holds what is staged, when something is.
        public var staged: String?
        public var remote: String?
        /// The first commit of all, which tells the repository where no remote does.
        public var root: String?
        /// Whether the bundle leaves out what the remote has.
        public var isPartial: Bool

        public init(
            branch: String?, tip: String, staged: String?, remote: String?, root: String? = nil, isPartial: Bool
        ) {
            self.branch = branch
            self.tip = tip
            self.staged = staged
            self.remote = remote
            self.root = root
            self.isPartial = isPartial
        }
    }

    /// The folder's place under the home folder, or its name alone when it is elsewhere. A checkout's is that of the
    /// whole of it.
    public var place: String
    /// Where in the checkout the chat works, empty for the whole of it.
    public var subfolder: String
    public var snapshot: String
    /// Nil for a folder without Git.
    public var checkout: Checkout?
    /// What stays where it is: files that hold secrets, and other repositories inside.
    public var leftBehind: [String]

    public init(place: String, subfolder: String, snapshot: String, checkout: Checkout?, leftBehind: [String]) {
        self.place = place
        self.subfolder = subfolder
        self.snapshot = snapshot
        self.checkout = checkout
        self.leftBehind = leftBehind
    }
}

/// Asks a Mac to move a chat of its own to Mac `destination`, or to the one that asks.
public struct ChatMoveRequest: Codable, Sendable, Equatable {
    public var sessionID: UUID
    public var destination: UUID?
    /// Whether the chat's folder goes too. Otherwise it goes on in `path` there, or in none.
    public var bringsFolder: Bool
    public var path: String?

    public init(sessionID: UUID, destination: UUID?, bringsFolder: Bool, path: String? = nil) {
        self.sessionID = sessionID
        self.destination = destination
        self.bringsFolder = bringsFolder
        self.path = path
    }
}

/// A part of a file that arrives before the chat it belongs to.
public struct ChatMovePiece: Codable, Sendable, Equatable {
    public var moveID: UUID
    public var name: String
    public var offset: Int
    public var data: Data

    public init(moveID: UUID, name: String, offset: Int, data: Data) {
        self.moveID = moveID
        self.name = name
        self.offset = offset
        self.data = data
    }
}

/// Has a Mac take the chat whose files it was sent as `moveID`.
public struct ChatMoveArrival: Codable, Sendable, Equatable {
    public var moveID: UUID
    public var folder: MovedFolder?
    /// The folder there to work in, when none came along.
    public var path: String?

    public init(moveID: UUID, folder: MovedFolder?, path: String? = nil) {
        self.moveID = moveID
        self.folder = folder
        self.path = path
    }
}

public enum ChatMoveAnswer: Codable, Sendable, Equatable {
    /// The chat is there now, as `sessionID`, without the files it names.
    case moved(sessionID: UUID, leftBehind: [String])
    /// The Mac has too little of the repository for a partial bundle.
    case needsWholeHistory
    case refused(String)
}
