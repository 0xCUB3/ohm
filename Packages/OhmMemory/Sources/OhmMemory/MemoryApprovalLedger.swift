import Darwin
import Foundation

/// An append-only JSON Lines file inside the vault (`.trust/`, `.journal/`). Appends are single `O_APPEND`
/// writes, opened with `O_NOFOLLOW` under a symlink-checked path, so the app and CLI can share it.
struct MemoryJSONLFile: Sendable {
    let url: URL
    let rootDirectory: URL

    func readLines() throws -> [Data] {
        try MemoryVault.assertNoSymlinks(under: rootDirectory, to: url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ENOENT { return [] }
            throw MemoryVaultError.invalidRelativePath(url.path)
        }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: true).readToEnd() ?? Data()
        return data.split(separator: 0x0A).map { Data($0) }
    }

    static func makeEncoder(withoutEscapingSlashes: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting =
            withoutEscapingSlashes ? [.sortedKeys, .withoutEscapingSlashes] : [.sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func append(_ line: Data) throws {
        try prepareDirectory()
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MemoryVaultError.invalidRelativePath(url.path) }
        defer { Darwin.close(fd) }
        var payload = Data(capacity: line.count + 1)
        payload.append(line)
        payload.append(0x0A)
        let written = payload.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard written == payload.count else { throw CocoaError(.fileWriteUnknown) }
    }

    func rewrite(_ lines: [Data]) throws {
        try prepareDirectory()
        let totalBytes = lines.reduce(0) { $0 + $1.count + 1 }
        var payload = Data(capacity: totalBytes)
        for line in lines {
            payload.append(line)
            payload.append(0x0A)
        }
        try payload.write(to: url, options: [.atomic])
    }

    var byteCount: Int {
        var st = stat()
        return lstat(url.path, &st) == 0 ? Int(st.st_size) : 0
    }

    var stamp: MemoryFileStamp? {
        MemoryFileStamp.of(path: url.path)
    }

    private func prepareDirectory() throws {
        try MemoryVault.assertNoSymlinks(under: rootDirectory, to: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
}

/// Digest-bound approvals for v2 notes, kept in `.trust/approvals.jsonl` outside the disposable index.
/// An entry approves exactly `approvalDigest(owner, scope, kind, id, body)`; any content or scope change, or a
/// hand-edited `source:` line on unapproved text, leaves the note unapproved and undeliverable.
struct MemoryApprovalLedger: Sendable {
    private struct Line: Codable {
        let key: String
        let digest: String?
        let at: Date
    }

    let file: MemoryJSONLFile
    private(set) var digests: [String: String] = [:]
    private var lineCount = 0
    private var loadedStamp: MemoryFileStamp?

    init(rootDirectory: URL) {
        file = MemoryJSONLFile(
            url: rootDirectory.appendingPathComponent(".trust/approvals.jsonl"), rootDirectory: rootDirectory)
    }

    static func key(owner: MemoryOwner, id: String) -> String {
        "\(owner.rawValue)/\(id)"
    }

    func isApproved(_ note: MemoryNoteFile) -> Bool {
        note.invalidReason == nil
            && digests[Self.key(owner: note.path.owner, id: note.metadata.id)] == note.approvalDigest
    }

    /// Reloads when another process changed the file since the last load.
    mutating func refreshIfChanged() throws {
        let current = file.stamp
        guard current != loadedStamp || (current == nil && lineCount > 0) else { return }
        digests = [:]
        lineCount = 0
        let decoder = MemoryJSONLFile.makeDecoder()
        for data in try file.readLines() {
            guard let line = try? decoder.decode(Line.self, from: data) else { continue }
            digests[line.key] = line.digest
            lineCount += 1
        }
        loadedStamp = current
    }

    mutating func approve(owner: MemoryOwner, id: String, digest: String, at date: Date) throws {
        try record(Line(key: Self.key(owner: owner, id: id), digest: digest, at: date))
    }

    mutating func revoke(owner: MemoryOwner, id: String, at date: Date) throws {
        guard digests[Self.key(owner: owner, id: id)] != nil else { return }
        try record(Line(key: Self.key(owner: owner, id: id), digest: nil, at: date))
    }

    private mutating func record(_ line: Line) throws {
        try refreshIfChanged()
        let encoder = MemoryJSONLFile.makeEncoder()
        try file.append(try encoder.encode(line))
        digests[line.key] = line.digest
        lineCount += 1
        // Compact once superseded lines outnumber live ones, so the ledger stays proportional to the vault.
        if lineCount > 2 * digests.count + 64 {
            let lines = try digests.keys.sorted().map { key in
                try encoder.encode(Line(key: key, digest: digests[key], at: line.at))
            }
            try file.rewrite(lines)
            lineCount = lines.count
        }
        loadedStamp = file.stamp
    }
}
