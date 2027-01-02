import CryptoKit
import Foundation
import OhmCore

/// Keeps the files of chats that move, each move's in a folder of its own, until the chat is where it goes.
public struct ChatMoveScratch: Sendable {
    // MARK: - Static Variables

    /// What other Macs send here.
    public static let arriving = Self(root: FileManager.default.temporaryDirectory.appending(path: "Ohm Moves"))
    /// What is packed here to go to another Mac.
    public static let leaving = Self(root: FileManager.default.temporaryDirectory.appending(path: "Ohm Moves Sent"))
    /// Longer than any move that still goes on leaves its files alone.
    private static let lifetime: TimeInterval = 6 * 3_600

    // MARK: - Variables

    private let root: URL

    // MARK: - Initializers

    public init(root: URL) { self.root = root }

    // MARK: - Actions - Folders

    public func folder(for id: UUID) throws -> URL {
        let folder = root.appending(path: id.uuidString)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    public func drop(_ id: UUID) { try? FileManager.default.removeItem(at: root.appending(path: id.uuidString)) }

    public func drop(_ name: String, of id: UUID) {
        guard Self.isName(name) else { return }
        try? FileManager.default.removeItem(at: root.appending(path: id.uuidString).appending(path: name))
    }

    /// Removes what moves that never ended left behind, as when a Mac went away or Ohm quit.
    public func sweep(now: Date = .now) {
        let manager = FileManager.default
        func contents(_ folder: URL) -> [URL] {
            (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]))
                ?? []
        }
        func changed(_ url: URL) -> Date? {
            try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        for folder in contents(root) where UUID(uuidString: folder.lastPathComponent) != nil {
            let last = ([folder] + contents(folder)).compactMap(changed).max() ?? .distantPast
            if now.timeIntervalSince(last) > Self.lifetime { try? manager.removeItem(at: folder) }
        }
    }

    // MARK: - Actions - Files

    /// Writes a part of a file where it goes, whichever parts came before it. One that comes again changes nothing.
    public func take(_ piece: ChatMovePiece) -> Bool {
        guard Self.isName(piece.name), piece.offset >= 0, let folder = try? folder(for: piece.moveID) else {
            return false
        }
        var data = piece.data
        if piece.isCompressed == true {
            guard let whole = try? (data as NSData).decompressed(using: .lzfse) as Data else { return false }
            data = whole
        }
        guard !piece.offset.addingReportingOverflow(data.count).overflow else { return false }
        let file = open(
            folder.appending(path: piece.name).path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        return data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let count = pwrite(
                    file, bytes.baseAddress! + written, bytes.count - written, off_t(piece.offset + written))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                written += count
            }
            return true
        }
    }

    /// Whether every one of `files` is here as it was sent.
    public func isWhole(_ files: [ChatMoveFile], of id: UUID) -> Bool {
        files.allSatisfy { file in
            guard Self.isName(file.name),
                let handle = try? FileHandle(
                    forReadingFrom: root.appending(path: id.uuidString).appending(path: file.name)),
                (try? handle.seekToEnd()) == UInt64(file.size), (try? handle.seek(toOffset: 0)) != nil
            else { return false }
            defer { try? handle.close() }
            var digest = SHA256()
            while let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty { digest.update(data: data) }
            return Data(digest.finalize()) == file.digest
        }
    }

    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0")
    }
}
