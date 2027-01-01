import Foundation

/// A folder on its way to another Mac with a chat that works in it. A Git bundle beside it holds the work: the commits
/// the other Mac lacks, and `snapshot`, a commit on top that holds every file as it is now.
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
        /// Whether the bundle leaves out what the remote or the other Mac has.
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
    /// The checkout's own `tip` when nothing in it has changed since.
    public var snapshot: String
    /// Nil for a folder without Git.
    public var checkout: Checkout?
    /// What stays where it is: files that hold secrets, and other repositories inside.
    public var leftBehind: [String]
    /// False when no bundle comes along, as the other Mac has the commit or gets it from the remote.
    public var hasBundle: Bool?

    public init(
        place: String, subfolder: String, snapshot: String, checkout: Checkout?, leftBehind: [String],
        hasBundle: Bool? = nil
    ) {
        self.hasBundle = hasBundle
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

/// How far a chat on its way to another Mac is.
public struct ChatMoveProgress: Codable, Sendable, Equatable {
    public enum Stage: String, Codable, Sendable {
        case packing, sending, opening
    }

    public var stage: Stage
    /// How much was sent, from 0 to 1, once it is known.
    public var fraction: Double?

    public init(_ stage: Stage, fraction: Double? = nil) {
        self.stage = stage
        self.fraction = fraction
    }

    public static let packing = Self(.packing)
    public static let opening = Self(.opening)
}

/// What a chat that is about to move works in, for the Mac it goes to to say what it has of it already.
public struct ChatMoveOffer: Codable, Sendable, Equatable {
    public struct Repository: Codable, Sendable, Equatable {
        /// The folder's place under the home folder, as `MovedFolder.place` tells it.
        public var place: String
        public var tip: String
        public var remote: String?
        public var root: String?

        public init(place: String, tip: String, remote: String?, root: String?) {
            self.place = place
            self.tip = tip
            self.remote = remote
            self.root = root
        }
    }

    /// Stays the same for as long as a chat is on its way to one Mac, however often it is tried.
    public var moveID: UUID
    public var spaceID: UUID?
    /// Nil for a chat that leaves its folder behind, and for a folder without Git.
    public var repository: Repository?

    public init(moveID: UUID, spaceID: UUID?, repository: Repository? = nil) {
        self.moveID = moveID
        self.spaceID = spaceID
        self.repository = repository
    }
}

/// What the Mac a chat goes to has already. One that answers at all takes pieces in any order, compressed and as plain
/// bytes, keeps them when it asks for more history, and takes a folder without a bundle.
public struct ChatMoveTerms: Codable, Sendable, Equatable {
    /// A chat that came before, whose sender never heard so.
    public struct Arrived: Codable, Sendable, Equatable {
        public var sessionID: UUID
        public var chat: MovedChat

        public init(sessionID: UUID, chat: MovedChat) {
            self.sessionID = sessionID
            self.chat = chat
        }
    }

    /// Why the chat can't come, which saves sending it.
    public var refusal: String?
    public var hasRepository: Bool
    public var hasTip: Bool
    /// The newest commits of its branches, which needn't be sent.
    public var commits: [String]
    /// The chat of the move that is offered, when it is there already.
    public var arrived: Arrived?

    public init(
        refusal: String? = nil, hasRepository: Bool = false, hasTip: Bool = false, commits: [String] = [],
        arrived: Arrived? = nil
    ) {
        self.arrived = arrived
        self.refusal = refusal
        self.hasRepository = hasRepository
        self.hasTip = hasTip
        self.commits = commits
    }
}

/// A part of a file that arrives before the chat it belongs to.
public struct ChatMovePiece: Codable, Sendable, Equatable {
    public var moveID: UUID
    public var name: String
    /// Where in the file the part goes, before compression.
    public var offset: Int
    public var data: Data
    /// Whether `data` is compressed, with LZFSE.
    public var isCompressed: Bool?

    public init(moveID: UUID, name: String, offset: Int, data: Data, isCompressed: Bool? = nil) {
        self.moveID = moveID
        self.name = name
        self.offset = offset
        self.data = data
        self.isCompressed = isCompressed
    }
}

/// A file as it was when it was sent, to tell whether it arrived whole.
public struct ChatMoveFile: Codable, Sendable, Equatable {
    public var name: String
    public var size: Int
    /// The SHA-256 of its bytes.
    public var digest: Data

    public init(name: String, size: Int, digest: Data) {
        self.name = name
        self.size = size
        self.digest = digest
    }
}

/// Has a Mac take the chat whose files it was sent as `moveID`.
public struct ChatMoveArrival: Codable, Sendable, Equatable {
    public var moveID: UUID
    public var folder: MovedFolder?
    /// The folder there to work in, when none came along.
    public var path: String?
    /// Every file that was sent. Nil from a Mac that sends them in order, without saying how they were.
    public var files: [ChatMoveFile]?

    public init(moveID: UUID, folder: MovedFolder?, path: String? = nil, files: [ChatMoveFile]? = nil) {
        self.moveID = moveID
        self.folder = folder
        self.path = path
        self.files = files
    }
}

/// A chat as it is on the Mac it moved to, which lets a device show it before it hears more.
public struct MovedChat: Codable, Sendable, Equatable {
    /// Where it works there.
    public var path: String?
    /// What its turns are called there, in order.
    public var turnIDs: [UUID]

    public init(path: String?, turnIDs: [UUID]) {
        self.path = path
        self.turnIDs = turnIDs
    }
}

public enum ChatMoveAnswer: Codable, Sendable, Equatable {
    /// The chat is there now, as `sessionID`, without the files it names.
    case moved(sessionID: UUID, leftBehind: [String], chat: MovedChat? = nil)
    /// The Mac has too little of the repository for a partial bundle.
    case needsWholeHistory
    case refused(String)
}
