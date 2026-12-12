import Compression
import CryptoKit
import Foundation
import SQLite3

public enum StorageError: Error, Sendable, Equatable {
    case sqlite(code: Int32, message: String)
    case compressionFailed
    case corruptBlob(sha256: String)
    case blobTooLarge

    /// The file is not a database or its pages are damaged, so retrying cannot help.
    var isCorruption: Bool {
        guard case .sqlite(let code, _) = self else { return false }
        return code & 0xFF == SQLITE_CORRUPT || code & 0xFF == SQLITE_NOTADB
    }
}

/// One `history_entries` row. `seq` is the rowid: it orders rows newest-first and keys every write,
/// so the table needs no second index. Ids are raw 16-byte UUIDs, which load ~2x faster than UUID text.
struct HistoryRow: Equatable, Sendable {
    var entry: HistoryEntry
    var seq: Int64
}

/// Local persistence: JSON state snapshots, relational history, drafts, and a content-addressed LZFSE blob store.
/// All database access is serialized on `queue`, so the class is safe to share across threads.
public final class OhmStorage: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ohm.storage")
    private var db: OpaquePointer?  // guarded by `queue`
    private let path: String
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens or creates the database. A file SQLite cannot read (truncated, zeroed, overwritten) is moved
    /// aside as `<path>.corrupt` and replaced with an empty database, so one bad write never disables storage.
    public init(path: String) throws {
        self.path = path
        do {
            db = try Self.open(path)
        } catch let error as StorageError where error.isCorruption {
            try Self.quarantine(path)
            db = try Self.open(path)
        }
    }

    /// Sets the damaged database aside and starts an empty one. For corruption a read finds past the header,
    /// where every later write would fail too.
    func recoverFromCorruption() throws {
        try queue.sync {
            sqlite3_close_v2(db)
            db = nil
            try Self.quarantine(path)
            db = try Self.open(path)
        }
    }

    /// Returns a configured connection, closing the handle on every failure.
    private static func open(_ path: String) throws -> OpaquePointer {
        var handle: OpaquePointer?
        var code = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        if code == SQLITE_OK, let handle {
            // The timeout must come first: the pragmas below need locks, and without it another connection's
            // lock fails them at once with SQLITE_BUSY.
            sqlite3_busy_timeout(handle, 5000)
            // auto_vacuum must precede WAL: once the header is written, SQLite ignores the change.
            code = sqlite3_exec(handle, """
                PRAGMA auto_vacuum=INCREMENTAL;
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                CREATE TABLE IF NOT EXISTS snapshots (
                    key TEXT PRIMARY KEY, json BLOB NOT NULL, updated_at REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS blobs (
                    sha256 TEXT PRIMARY KEY, raw_size INTEGER NOT NULL, stored_size INTEGER NOT NULL,
                    refcount INTEGER NOT NULL, last_access REAL NOT NULL, payload BLOB NOT NULL);
                CREATE INDEX IF NOT EXISTS blobs_lru ON blobs(last_access);
                CREATE TABLE IF NOT EXISTS drafts (
                    origin TEXT NOT NULL, url TEXT NOT NULL, field_sig TEXT NOT NULL,
                    text TEXT NOT NULL, updated_at REAL NOT NULL,
                    PRIMARY KEY (origin, url, field_sig));
                CREATE TABLE IF NOT EXISTS history_entries (
                    seq INTEGER PRIMARY KEY, id BLOB NOT NULL, url TEXT NOT NULL, title TEXT NOT NULL,
                    etld1 TEXT NOT NULL, space_id BLOB NOT NULL, visit_count INTEGER NOT NULL, visited_at REAL NOT NULL);
                """, nil, nil, nil)
            if code == SQLITE_OK { return handle }
        }
        let error = StorageError.sqlite(code: code, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open \(path)")
        sqlite3_close(handle)
        throw error
    }

    /// Moves the database and its WAL to `<path>.corrupt`, where SQLite can still open them for recovery.
    private static func quarantine(_ path: String) throws {
        let files = FileManager.default
        for suffix in ["", "-wal", "-shm"] where files.fileExists(atPath: path + suffix) {
            let backup = path + ".corrupt" + suffix
            try? files.removeItem(atPath: backup)
            try files.moveItem(atPath: path + suffix, toPath: backup)
        }
    }

    deinit {
        sqlite3_close_v2(db)
    }

    // MARK: - Snapshots

    public func saveSnapshot(_ json: Data, key: String) throws {
        try queue.sync { try writeSnapshot(json, key: key) }
    }

    /// Writes a snapshot and applies history row changes in one transaction: deletes by `seq`, then
    /// upserts by `seq`. `replaceHistory` empties the table first, so rows the caller never loaded cannot linger.
    func saveSnapshot(
        _ json: Data, key: String, upsertingHistory upserts: [HistoryRow], deletingHistorySeqs deletes: [Int64], replaceHistory: Bool
    ) throws {
        try queue.sync {
            try exec("BEGIN IMMEDIATE")
            do {
                try writeSnapshot(json, key: key)
                if replaceHistory { try exec("DELETE FROM history_entries") }
                try batch("DELETE FROM history_entries WHERE seq = ?", deletes) { sqlite3_bind_int64($0, 1, $1) }
                try batch("""
                    INSERT OR REPLACE INTO history_entries (seq, id, url, title, etld1, space_id, visit_count, visited_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, upserts) { stmt, row in
                    sqlite3_bind_int64(stmt, 1, row.seq)
                    bindUUID(stmt, 2, row.entry.id)
                    bindText(stmt, 3, row.entry.urlString)
                    bindText(stmt, 4, row.entry.title)
                    bindText(stmt, 5, row.entry.etld1)
                    bindUUID(stmt, 6, row.entry.spaceID)
                    sqlite3_bind_int64(stmt, 7, Int64(row.entry.visitCount))
                    // Reference-date seconds are the Date's own storage, so the value round-trips bit-exactly.
                    sqlite3_bind_double(stmt, 8, row.entry.lastVisit.timeIntervalSinceReferenceDate)
                }
                try exec("COMMIT")
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    /// All history rows, newest first. Rows whose ids are not 16 bytes are skipped.
    func loadHistory() throws -> [HistoryRow] {
        try queue.sync {
            try step("""
                SELECT seq, id, url, title, etld1, space_id, visit_count, visited_at
                FROM history_entries ORDER BY seq DESC
                """) { stmt -> HistoryRow? in
                guard let id = uuidColumn(stmt, 1), let spaceID = uuidColumn(stmt, 5) else { return nil }
                return HistoryRow(
                    entry: HistoryEntry(
                        id: id, urlString: textColumn(stmt, 2), title: textColumn(stmt, 3), etld1: textColumn(stmt, 4),
                        spaceID: spaceID, visitCount: Int(sqlite3_column_int64(stmt, 6)),
                        lastVisit: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(stmt, 7))
                    ),
                    seq: sqlite3_column_int64(stmt, 0)
                )
            }.compactMap { $0 }
        }
    }

    public func loadSnapshot(key: String) throws -> Data? {
        try queue.sync {
            try step("SELECT json FROM snapshots WHERE key = ?", bind: { bindText($0, 1, key) }) {
                blobColumn($0, 0)
            }.first
        }
    }

    // MARK: - Drafts

    public func saveDraft(_ draft: SavedDraft) throws {
        try queue.sync {
            try write("""
                INSERT INTO drafts (origin, url, field_sig, text, updated_at) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(origin, url, field_sig) DO UPDATE SET text = excluded.text, updated_at = excluded.updated_at
                """) {
                bindText($0, 1, draft.origin)
                bindText($0, 2, draft.urlString)
                bindText($0, 3, draft.fieldSignature)
                bindText($0, 4, draft.text)
                sqlite3_bind_double($0, 5, draft.updatedAt.timeIntervalSince1970)
            }
        }
    }

    public func loadDraft(origin: String, urlString: String, fieldSignature: String) throws -> SavedDraft? {
        try queue.sync {
            try step(
                "SELECT text, updated_at FROM drafts WHERE origin = ? AND url = ? AND field_sig = ?",
                bind: {
                    bindText($0, 1, origin)
                    bindText($0, 2, urlString)
                    bindText($0, 3, fieldSignature)
                }
            ) {
                SavedDraft(
                    origin: origin,
                    urlString: urlString,
                    fieldSignature: fieldSignature,
                    text: textColumn($0, 0),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double($0, 1))
                )
            }.first
        }
    }

    // MARK: - Blob store

    /// Stores `data` under its SHA-256 and returns the digest. Re-putting identical bytes bumps the refcount.
    /// The upsert is a single statement, so concurrent writers (even on separate connections) never collide.
    public func putBlob(_ data: Data) throws -> String {
        guard data.count <= BlobCodec.maxRawSize else { throw StorageError.blobTooLarge }
        let sha = Self.digest(data)
        let packed = try BlobCodec.encode(data)
        return try queue.sync {
            try write("""
                INSERT INTO blobs (sha256, raw_size, stored_size, refcount, last_access, payload) VALUES (?, ?, ?, 1, ?, ?)
                ON CONFLICT(sha256) DO UPDATE SET refcount = refcount + 1, last_access = excluded.last_access
                """) {
                bindText($0, 1, sha)
                sqlite3_bind_int64($0, 2, Int64(data.count))
                sqlite3_bind_int64($0, 3, Int64(packed.count))
                sqlite3_bind_double($0, 4, Date().timeIntervalSince1970)
                bindBlob($0, 5, packed)
            }
            return sha
        }
    }

    /// Returns the original bytes, or nil if the blob is absent (for example, after eviction).
    /// Throws `corruptBlob` if the stored length is out of range or the decoded digest does not match.
    public func getBlob(sha256 sha: String) throws -> Data? {
        try queue.sync {
            guard let row = try step(
                "SELECT raw_size, payload FROM blobs WHERE sha256 = ?",
                bind: { bindText($0, 1, sha) },
                row: { (Int(sqlite3_column_int64($0, 0)), blobColumn($0, 1)) }
            ).first else { return nil }
            try write("UPDATE blobs SET last_access = ? WHERE sha256 = ?") {
                sqlite3_bind_double($0, 1, Date().timeIntervalSince1970)
                bindText($0, 2, sha)
            }
            // Validate the stored length before it sizes the decode buffer.
            guard (0...BlobCodec.maxRawSize).contains(row.0) else { throw StorageError.corruptBlob(sha256: sha) }
            let raw = try BlobCodec.decode(row.1, rawSize: row.0)
            guard Self.digest(raw) == sha else { throw StorageError.corruptBlob(sha256: sha) }
            return raw
        }
    }

    /// Evicts least-recently-accessed blobs until the total stored size is within `maxBytes`.
    public func evictIfNeeded(maxBytes: Int64) throws {
        try queue.sync {
            var total = try step("SELECT COALESCE(SUM(stored_size), 0) FROM blobs", row: { sqlite3_column_int64($0, 0) }).first ?? 0
            guard total > maxBytes else { return }
            let candidates = try step("SELECT sha256, stored_size FROM blobs ORDER BY last_access ASC") {
                (textColumn($0, 0), sqlite3_column_int64($0, 1))
            }
            for (sha, size) in candidates where total > maxBytes {
                try write("DELETE FROM blobs WHERE sha256 = ?") { bindText($0, 1, sha) }
                total -= size
            }
            try exec("PRAGMA incremental_vacuum")
        }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - SQLite helpers (call only on `queue`)

    private func exec(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(db, sql, nil, nil, &error)
        guard code == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(error)
            throw StorageError.sqlite(code: code, message: message)
        }
    }

    private func step<T>(
        _ sql: String,
        bind: (OpaquePointer) -> Void = { _ in },
        row: (OpaquePointer) -> T
    ) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        var rows: [T] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: rows.append(row(stmt))
            case SQLITE_DONE: return rows
            default: throw lastError()
            }
        }
    }

    private func write(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }) throws {
        _ = try step(sql, bind: bind) { _ in () }
    }

    private func writeSnapshot(_ json: Data, key: String) throws {
        try write("INSERT OR REPLACE INTO snapshots (key, json, updated_at) VALUES (?, ?, ?)") {
            bindText($0, 1, key)
            bindBlob($0, 2, json)
            sqlite3_bind_double($0, 3, Date().timeIntervalSince1970)
        }
    }

    /// Steps one compiled statement per item.
    private func batch<Item>(_ sql: String, _ items: [Item], bind: (OpaquePointer, Item) -> Void) throws {
        guard !items.isEmpty else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw lastError() }
        defer { sqlite3_finalize(stmt) }
        for item in items {
            bind(stmt, item)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastError() }
            sqlite3_reset(stmt)
        }
    }

    private func lastError() -> StorageError {
        StorageError.sqlite(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)))
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, transient)
    }

    private func bindBlob(_ stmt: OpaquePointer, _ index: Int32, _ data: Data) {
        // A NULL pointer binds SQL NULL, so empty payloads need an explicit zero-length blob.
        guard !data.isEmpty else { sqlite3_bind_zeroblob(stmt, index, 0); return }
        _ = data.withUnsafeBytes { sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32($0.count), transient) }
    }

    private func bindUUID(_ stmt: OpaquePointer, _ index: Int32, _ id: UUID) {
        _ = withUnsafeBytes(of: id.uuid) { sqlite3_bind_blob(stmt, index, $0.baseAddress, 16, transient) }
    }

    private func uuidColumn(_ stmt: OpaquePointer, _ column: Int32) -> UUID? {
        guard sqlite3_column_bytes(stmt, column) == 16, let pointer = sqlite3_column_blob(stmt, column) else { return nil }
        var raw = UUID().uuid
        withUnsafeMutableBytes(of: &raw) { $0.copyMemory(from: UnsafeRawBufferPointer(start: pointer, count: 16)) }
        return UUID(uuid: raw)
    }

    private func textColumn(_ stmt: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(stmt, column).map { String(cString: $0) } ?? ""
    }

    private func blobColumn(_ stmt: OpaquePointer, _ column: Int32) -> Data {
        guard let pointer = sqlite3_column_blob(stmt, column) else { return Data() }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(stmt, column)))
    }
}

/// Zero-dependency LZFSE codec from the system Compression framework.
enum BlobCodec {
    static let maxRawSize = 64 * 1024 * 1024

    static func encode(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return Data() }
        var out = Data(count: data.count + 4096)  // LZFSE can grow incompressible input slightly
        let written = out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(
                    dst.baseAddress!.assumingMemoryBound(to: UInt8.self), dst.count,
                    src.baseAddress!.assumingMemoryBound(to: UInt8.self), src.count,
                    nil, COMPRESSION_LZFSE
                )
            }
        }
        guard written > 0 else { throw StorageError.compressionFailed }
        return out.prefix(written)
    }

    static func decode(_ stored: Data, rawSize: Int) throws -> Data {
        guard rawSize > 0 else { return Data() }
        guard !stored.isEmpty else { throw StorageError.compressionFailed }
        var out = Data(count: rawSize)
        let written = out.withUnsafeMutableBytes { dst in
            stored.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.baseAddress!.assumingMemoryBound(to: UInt8.self), rawSize,
                    src.baseAddress!.assumingMemoryBound(to: UInt8.self), stored.count,
                    nil, COMPRESSION_LZFSE
                )
            }
        }
        guard written == rawSize else { throw StorageError.compressionFailed }
        return out
    }
}
