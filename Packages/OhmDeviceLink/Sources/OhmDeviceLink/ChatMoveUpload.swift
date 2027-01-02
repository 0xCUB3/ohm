import CryptoKit
import Foundation
import OhmCore

/// Sends the files of a chat that moves, several parts at a time and each compressed where that makes it smaller.
public struct ChatMoveUpload: Sendable {
    // MARK: - Static Variables

    static let pieceSize = 512 * 1024
    /// Enough to fill a fast link that is far away, and little enough that other calls don't wait long behind it.
    static let window = 4
    private static let sampleSize = 64 * 1024

    // MARK: - Variables

    private let moveID: UUID
    /// Whether the other Mac takes parts in any order and compressed.
    private let isParallel: Bool
    private let send: @Sendable (ChatMovePiece) async throws -> Void

    // MARK: - Initializers

    public init(moveID: UUID, isParallel: Bool, send: @escaping @Sendable (ChatMovePiece) async throws -> Void) {
        self.moveID = moveID
        self.isParallel = isParallel
        self.send = send
    }

    // MARK: - Actions

    /// Sends every file by its name, tells `onSent` of the bytes that arrived, and answers how each file was.
    @concurrent
    public func send(
        _ files: [String: URL], onSent: @escaping @Sendable (Int) async -> Void = { _ in }
    ) async throws -> [ChatMoveFile] {
        try await withThrowingTaskGroup(of: Int.self) { group in
            var underway = 0
            var sent: [ChatMoveFile] = []
            for (name, url) in files.sorted(by: { $0.key < $1.key }) {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                var digest = SHA256()
                var offset = 0
                var isCompressible = false
                while true {
                    let data = try file.read(upToCount: Self.pieceSize) ?? Data()
                    // An empty file is one empty part.
                    if data.isEmpty, offset > 0 { break }
                    if offset == 0 { isCompressible = isParallel && Self.shrinks(data.prefix(Self.sampleSize)) }
                    digest.update(data: data)
                    if underway == (isParallel ? Self.window : 1), let count = try await group.next() {
                        underway -= 1
                        await onSent(count)
                    }
                    group.addTask { [offset, isCompressible] in
                        try Task.checkCancellation()
                        var piece = ChatMovePiece(moveID: moveID, name: name, offset: offset, data: data)
                        if isCompressible, let small = Self.compressed(data) {
                            piece.data = small
                            piece.isCompressed = true
                        }
                        try await send(piece)
                        return data.count
                    }
                    underway += 1
                    offset += data.count
                    if data.count < Self.pieceSize { break }
                }
                sent.append(ChatMoveFile(name: name, size: offset, digest: Data(digest.finalize())))
            }
            for try await count in group { await onSent(count) }
            return sent
        }
    }

    private static func shrinks(_ sample: Data) -> Bool {
        compressed(Data(sample)).map { $0.count * 10 < sample.count * 9 } ?? false
    }

    private static func compressed(_ data: Data) -> Data? {
        guard !data.isEmpty, let small = try? (data as NSData).compressed(using: .lzfse) as Data,
            small.count < data.count
        else { return nil }
        return small
    }
}
