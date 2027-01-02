import Foundation
import OhmCore

/// How a chat that moves goes over the link.
public enum ChatMoveWire {
    // MARK: - Static Variables

    public static let offerMethod = "offerChat"
    public static let bytesMethod = "moveBytes"
    public static let dropMethod = "dropMove"
    public static let stopMethod = "stopMove"
    public static let progressKind = "chat.move"

    // MARK: - Actions

    static func encode(_ piece: ChatMovePiece) throws -> Data {
        var head = piece
        head.data = Data()
        return try DeviceLinkCodec.join(head, piece.data)
    }

    public static func piece(from payload: Data) throws -> ChatMovePiece {
        var (piece, bytes) = try DeviceLinkCodec.split(ChatMovePiece.self, from: payload)
        piece.data = bytes
        return piece
    }

    public static func event(_ progress: ChatMoveProgress, of sessionID: UUID) throws -> LinkStreamEvent {
        LinkStreamEvent(
            capability: "agents", sessionID: sessionID, kind: progressKind,
            payload: try DeviceLinkCodec.encode(progress))
    }
}
