import CryptoKit
import Darwin
import Foundation
import SQLite3

// MARK: - Types

/// `(dev, ino, size, mtime_ns, ctime_ns)` of a file. Equal stamps mean the bytes need no re-hash.
public struct MemoryFileStamp: Sendable, Equatable, Hashable {
    public let device: Int64
    public let inode: Int64
    public let size: Int64
    public let modifiedNanoseconds: Int64
    public let changedNanoseconds: Int64

    /// `lstat` of a regular file, or `nil` when it is missing, a symlink, or not a regular file.
    public static func of(path: String) -> MemoryFileStamp? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return MemoryFileStamp(
            device: Int64(st.st_dev),
            inode: Int64(st.st_ino),
            size: Int64(st.st_size),
            modifiedNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
            changedNanoseconds: Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec)
        )
    }
}

/// One indexable block derived from a note file.
struct IndexedNote: Sendable {
    let id: String
    let owner: MemoryOwner
    let kind: MemoryBlockMetadata.Kind
    let scopeJSON: String
    let scopeLabel: String
    let title: String
    let metadataJSON: String
    let excerpt: String
    let tokenCost: Int
    let pin: Bool
    let muted: Bool
    let approved: Bool
    let updatedAt: Date
    let expiresAt: Date?
    let hitCount: Int
    let routes: [MemoryRouteKey]
}

/// A routing key: `(kind, key)` under a block's owner.
struct MemoryRouteKey: Sendable, Hashable {
    let kind: String
    let key: String
}

enum NoteIndexChange: Sendable {
    /// The file's current stamp and digest, and its block when it is indexable.
    case upsert(path: String, stamp: MemoryFileStamp, digest: String, note: IndexedNote?)
    /// Same bytes, new stamp (for example a `touch`).
    case restamp(path: String, stamp: MemoryFileStamp)
    case remove(path: String)
}

/// A block a route or lexical match proposed for delivery, with the file identity it was indexed from.
struct MemoryRouteCandidate: Sendable {
    let id: String
    let owner: MemoryOwner
    let file: String
    let title: String
    let scopeLabel: String
    let kind: String
    let excerpt: String
    let tokenCost: Int
    let pin: Bool
    let updatedAt: Double
    let hitCount: Int
    let stamp: MemoryFileStamp
    var reason: MemoryDeliveryReceipt.MatchReason
    var lexicalRank: Double
    var isExternal: Bool = false

    /// Whether the file on disk still matches the stamp this candidate was indexed from.
    func isCurrentOnDisk(rootPrefix: String) -> Bool {
        MemoryFileStamp.of(path: isExternal ? file : rootPrefix + file) == stamp
    }
}

/// One indexed block row, for listings such as pending approvals.
struct MemoryBlockRow: Sendable {
    let id: String
    let owner: MemoryOwner
    let file: String
    let approved: Bool
}

// MARK: - v2 note index

extension MemorySearchIndex {
    static let noteSchema = """
        CREATE TABLE IF NOT EXISTS files(
            path TEXT PRIMARY KEY,
            dev INTEGER NOT NULL, ino INTEGER NOT NULL, size INTEGER NOT NULL,
            mtime_ns INTEGER NOT NULL, ctime_ns INTEGER NOT NULL,
            digest TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS blocks(
            rid INTEGER PRIMARY KEY,
            id TEXT NOT NULL UNIQUE,
            owner TEXT NOT NULL,
            file TEXT NOT NULL,
            revision TEXT NOT NULL,
            kind TEXT NOT NULL,
            scope_json TEXT NOT NULL,
            scope_label TEXT NOT NULL,
            title TEXT NOT NULL,
            metadata_json TEXT NOT NULL,
            excerpt TEXT NOT NULL,
            token_cost INTEGER NOT NULL,
            pin INTEGER NOT NULL,
            muted INTEGER NOT NULL,
            approved INTEGER NOT NULL,
            updated_at REAL NOT NULL,
            expires_at REAL,
            hit_count INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS blocks_file ON blocks(file);
        CREATE INDEX IF NOT EXISTS blocks_owner ON blocks(owner, approved);
        CREATE TABLE IF NOT EXISTS routes(
            owner TEXT NOT NULL,
            kind TEXT NOT NULL,
            key TEXT NOT NULL,
            block_id TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS routes_lookup ON routes(owner, kind, key);
        CREATE INDEX IF NOT EXISTS routes_block ON routes(block_id);
        CREATE TABLE IF NOT EXISTS owners(
            owner TEXT PRIMARY KEY,
            fts TEXT NOT NULL
        );
        """

    /// Whether a SQLite connection is currently open.
    public var isOpen: Bool { handleBox.pointer != nil }

    /// Finalizes cached statements and closes the connection. The next query reopens lazily.
    public func close() {
        ftsTableCache.removeAll()
        if handleBox.close() {
            spy?.recordIndexOperation("close")
        }
    }

    /// Closes the connection and deletes the index, which the next query starts anew.
    func discard() {
        close()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: databaseURL.path + suffix)
        }
    }

    // MARK: - Writes

    /// Applies file-level changes in one immediate transaction; returns block IDs skipped because another file
    /// already owns them. Zero SQLite I/O in a Private Space.
    @discardableResult
    func applyNoteChanges(_ changes: [NoteIndexChange], isPrivateSpace: Bool) throws -> [String] {
        guard !isPrivateSpace, !changes.isEmpty else { return [] }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("applyNoteChanges:\(changes.count)")
        var conflicts: [String] = []
        try inImmediateTransaction(handle) {
            for change in changes {
                switch change {
                case .remove(let path):
                    try removeBlocks(handle, file: path)
                    try write(handle, "DELETE FROM files WHERE path = ?") { bindText($0, 1, path) }
                case .restamp(let path, let stamp):
                    try write(
                        handle, "UPDATE files SET dev = ?, ino = ?, size = ?, mtime_ns = ?, ctime_ns = ? WHERE path = ?"
                    ) {
                        bindStamp($0, stamp, from: 1)
                        bindText($0, 6, path)
                    }
                case .upsert(let path, let stamp, let digest, let note):
                    try removeBlocks(handle, file: path)
                    if let note, try !insertBlock(handle, note, file: path, revision: digest) {
                        // Leave conflicting paths unstamped so a later refresh retries once the conflict resolves.
                        try write(handle, "DELETE FROM files WHERE path = ?") { bindText($0, 1, path) }
                        conflicts.append(note.id)
                    } else {
                        try write(
                            handle,
                            "INSERT OR REPLACE INTO files(dev, ino, size, mtime_ns, ctime_ns, path, digest) VALUES (?, ?, ?, ?, ?, ?, ?)"
                        ) {
                            bindStamp($0, stamp, from: 1)
                            bindText($0, 6, path)
                            bindText($0, 7, digest)
                        }
                    }
                }
            }
        }
        return conflicts
    }

    private func removeBlocks(_ handle: OpaquePointer, file: String) throws {
        let sql = "SELECT rid, owner, title, excerpt, id FROM blocks WHERE file = ?"
        let rows = try queryRows(
            handle, sql, bind: { bindText($0, 1, file) },
            row: {
                (
                    sqlite3_column_int64($0, 0), MemoryOwner(rawValue: textColumn($0, 1)), textColumn($0, 2),
                    textColumn($0, 3), textColumn($0, 4)
                )
            })
        for (rid, owner, title, excerpt, id) in rows {
            let fts = try ftsTable(handle, for: owner)
            try write(handle, "INSERT INTO \(fts)(\(fts), rowid, title, excerpt) VALUES ('delete', ?, ?, ?)") {
                sqlite3_bind_int64($0, 1, rid)
                bindText($0, 2, title)
                bindText($0, 3, excerpt)
            }
            try write(handle, "DELETE FROM routes WHERE block_id = ?") { bindText($0, 1, id) }
            try write(handle, "DELETE FROM blocks WHERE rid = ?") { sqlite3_bind_int64($0, 1, rid) }
        }
    }

    /// Inserts a block, its FTS row, and its routes. Returns `false` when the ID already belongs to another file.
    private func insertBlock(_ handle: OpaquePointer, _ note: IndexedNote, file: String, revision: String) throws
        -> Bool
    {
        let existing = try queryRows(
            handle, "SELECT file FROM blocks WHERE id = ?", bind: { bindText($0, 1, note.id) },
            row: { textColumn($0, 0) })
        guard existing.isEmpty else { return false }
        try write(
            handle,
            """
            INSERT INTO blocks(id, owner, file, revision, kind, scope_json, scope_label, title, metadata_json, excerpt,
                               token_cost, pin, muted, approved, updated_at, expires_at, hit_count)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        ) { stmt in
            bindText(stmt, 1, note.id)
            bindText(stmt, 2, note.owner.rawValue)
            bindText(stmt, 3, file)
            bindText(stmt, 4, revision)
            bindText(stmt, 5, note.kind.rawValue)
            bindText(stmt, 6, note.scopeJSON)
            bindText(stmt, 7, note.scopeLabel)
            bindText(stmt, 8, note.title)
            bindText(stmt, 9, note.metadataJSON)
            bindText(stmt, 10, note.excerpt)
            sqlite3_bind_int64(stmt, 11, Int64(note.tokenCost))
            sqlite3_bind_int(stmt, 12, note.pin ? 1 : 0)
            sqlite3_bind_int(stmt, 13, note.muted ? 1 : 0)
            sqlite3_bind_int(stmt, 14, note.approved ? 1 : 0)
            sqlite3_bind_double(stmt, 15, note.updatedAt.timeIntervalSince1970)
            if let expires = note.expiresAt {
                sqlite3_bind_double(stmt, 16, expires.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 16)
            }
            sqlite3_bind_int64(stmt, 17, Int64(note.hitCount))
        }
        let rid = sqlite3_last_insert_rowid(handle)
        let fts = try ftsTable(handle, for: note.owner, create: true)
        try write(handle, "INSERT INTO \(fts)(rowid, title, excerpt) VALUES (?, ?, ?)") {
            sqlite3_bind_int64($0, 1, rid)
            bindText($0, 2, note.title)
            bindText($0, 3, note.excerpt)
        }
        for route in Set(note.routes) {
            try write(handle, "INSERT INTO routes(owner, kind, key, block_id) VALUES (?, ?, ?, ?)") {
                bindText($0, 1, note.owner.rawValue)
                bindText($0, 2, route.kind)
                bindText($0, 3, route.key)
                bindText($0, 4, note.id)
            }
        }
        return true
    }

    /// Each owner gets its own external-content FTS5 table over `blocks`, so BM25 statistics (document count,
    /// lengths, term frequencies) never include another Space's notes.
    private func ftsTable(_ handle: OpaquePointer, for owner: MemoryOwner, create: Bool = false) throws -> String {
        if let cached = ftsTableCache[owner] { return cached }
        let name = "note_fts_" + MemoryVault.sha256Hex(Data(owner.rawValue.utf8)).prefix(16)
        if try knownFTSTable(handle, for: owner) == nil {
            guard create else { return name }
            try exec(
                handle,
                """
                CREATE VIRTUAL TABLE IF NOT EXISTS \(name) USING fts5(
                    title, excerpt, content='blocks', content_rowid='rid',
                    tokenize='porter unicode61 remove_diacritics 2'
                );
                """)
            try write(handle, "INSERT INTO owners(owner, fts) VALUES (?, ?)") {
                bindText($0, 1, owner.rawValue)
                bindText($0, 2, name)
            }
        }
        ftsTableCache[owner] = name
        return name
    }

    // MARK: - Reads

    /// The FTS5 table already created for `owner`, if any.
    func knownFTSTable(_ handle: OpaquePointer, for owner: MemoryOwner) throws -> String? {
        try queryRows(
            handle, "SELECT fts FROM owners WHERE owner = ?", bind: { bindText($0, 1, owner.rawValue) },
            row: { textColumn($0, 0) }
        ).first
    }

    /// Every indexed file's stamp and digest, for incremental reconciliation.
    func fileStamps(isPrivateSpace: Bool) throws -> [String: (stamp: MemoryFileStamp, digest: String)] {
        guard !isPrivateSpace else { return [:] }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("fileStamps")
        let stmt = try preparedStatement(
            handle, "SELECT path, dev, ino, size, mtime_ns, ctime_ns, digest FROM files")
        defer { sqlite3_reset(stmt) }
        var stamps: [String: (stamp: MemoryFileStamp, digest: String)] = [:]
        while true {
            let stepCode = sqlite3_step(stmt)
            if stepCode == SQLITE_ROW {
                let path = textColumn(stmt, 0)
                if stamps[path] == nil {
                    stamps[path] = (stamp: stampColumns(stmt, from: 1), digest: textColumn(stmt, 6))
                }
            } else if stepCode == SQLITE_DONE {
                break
            } else {
                throw MemorySearchIndexError.sqlite(code: stepCode, message: String(cString: sqlite3_errmsg(handle)))
            }
        }
        return stamps
    }

    /// The file holding `id`, if the block belongs to one of `owners` (`nil` means any owner).
    func blockFile(id: String, owners: [MemoryOwner]?) throws -> String? {
        guard owners?.isEmpty != true else { return nil }
        let handle = try openIfNeeded()
        let stmt = try preparedStatement(handle, "SELECT owner, file FROM blocks WHERE id = ?")
        bindText(stmt, 1, id)
        defer { sqlite3_reset(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let owner = MemoryOwner(rawValue: textColumn(stmt, 0))
        return owners.map { $0.contains(owner) } ?? true ? textColumn(stmt, 1) : nil
    }

    func blockRows(owners: [MemoryOwner], approved: Bool?) throws -> [MemoryBlockRow] {
        guard !owners.isEmpty else { return [] }
        let handle = try openIfNeeded()
        var rows: [MemoryBlockRow] = []
        for owner in owners {
            let filter = approved.map { " AND approved = \($0 ? 1 : 0)" } ?? ""
            rows += try queryRows(
                handle, "SELECT id, file, approved FROM blocks WHERE owner = ?\(filter) ORDER BY id",
                bind: { bindText($0, 1, owner.rawValue) },
                row: {
                    MemoryBlockRow(
                        id: textColumn($0, 0), owner: owner, file: textColumn($0, 1),
                        approved: sqlite3_column_int($0, 2) != 0)
                })
        }
        return rows
    }

    /// Route and lexical candidates for one turn: approved, unmuted, unexpired blocks of `owners` only.
    /// Every lookup is an indexed `(owner, kind, key)` probe through a cached statement; nothing walks the tree.
    func routeCandidates(
        owners: [MemoryOwner],
        keys: [(route: MemoryRouteKey, reason: MemoryDeliveryReceipt.MatchReason)],
        query: String?,
        now: Date,
        perKeyLimit: Int = 8,
        lexicalLimit: Int = 8
    ) throws -> [MemoryRouteCandidate] {
        guard !owners.isEmpty else { return [] }
        let handle = try openIfNeeded()
        let columns =
            "b.id, b.file, b.title, b.scope_label, b.kind, b.excerpt, b.token_cost, b.pin, b.updated_at, b.hit_count, f.dev, f.ino, f.size, f.mtime_ns, f.ctime_ns"
        let routeSQL = """
            SELECT \(columns) FROM routes r
            JOIN blocks b ON b.id = r.block_id AND b.owner = r.owner
            JOIN files f ON f.path = b.file
            WHERE r.owner = ?1 AND r.kind = ?2 AND r.key = ?3 AND b.approved = 1 AND b.muted = 0
              AND (b.expires_at IS NULL OR b.expires_at > ?4)
            ORDER BY b.pin DESC, b.updated_at DESC, b.id
            LIMIT \(perKeyLimit)
            """
        var candidates: [MemoryRouteCandidate] = []
        let stmt = try preparedStatement(handle, routeSQL)
        for owner in owners {
            for (route, reason) in keys {
                sqlite3_reset(stmt)
                bindText(stmt, 1, owner.rawValue)
                bindText(stmt, 2, route.kind)
                bindText(stmt, 3, route.key)
                sqlite3_bind_double(stmt, 4, now.timeIntervalSince1970)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    candidates.append(candidate(stmt, owner: owner, reason: reason, rank: 0))
                }
            }
        }
        sqlite3_reset(stmt)

        let plans = query.map { Self.matchPlans(for: $0, columns: "{title excerpt}") } ?? []
        guard !plans.isEmpty else { return candidates }
        for owner in owners {
            guard let fts = try knownFTSTable(handle, for: owner) else { continue }
            let lexical = try preparedStatement(
                handle,
                """
                SELECT \(columns), bm25(\(fts)) FROM \(fts)
                JOIN blocks b ON b.rid = \(fts).rowid
                JOIN files f ON f.path = b.file
                WHERE \(fts) MATCH ?1 AND b.approved = 1 AND b.muted = 0 AND (b.expires_at IS NULL OR b.expires_at > ?2)
                ORDER BY bm25(\(fts)) LIMIT \(lexicalLimit)
                """)
            for (tierIndex, plan) in plans.enumerated() {
                sqlite3_reset(lexical)
                bindText(lexical, 1, plan.expression)
                sqlite3_bind_double(lexical, 2, now.timeIntervalSince1970)
                let tierPenalty = Double(tierIndex) * 0.25
                var found = false
                while sqlite3_step(lexical) == SQLITE_ROW {
                    candidates.append(
                        candidate(
                            lexical, owner: owner, reason: .lexicalBM25,
                            rank: sqlite3_column_double(lexical, 15) + tierPenalty))
                    found = true
                }
                if found { break }
            }
            sqlite3_reset(lexical)
        }
        return candidates
    }

    private func candidate(
        _ stmt: OpaquePointer, owner: MemoryOwner, reason: MemoryDeliveryReceipt.MatchReason, rank: Double
    ) -> MemoryRouteCandidate {
        MemoryRouteCandidate(
            id: textColumn(stmt, 0),
            owner: owner,
            file: textColumn(stmt, 1),
            title: textColumn(stmt, 2),
            scopeLabel: textColumn(stmt, 3),
            kind: textColumn(stmt, 4),
            excerpt: textColumn(stmt, 5),
            tokenCost: Int(sqlite3_column_int64(stmt, 6)),
            pin: sqlite3_column_int(stmt, 7) != 0,
            updatedAt: sqlite3_column_double(stmt, 8),
            hitCount: Int(sqlite3_column_int64(stmt, 9)),
            stamp: stampColumns(stmt, from: 10),
            reason: reason,
            lexicalRank: rank
        )
    }

    // MARK: - Statement helpers

    private func bindStamp(_ stmt: OpaquePointer, _ stamp: MemoryFileStamp, from index: Int32) {
        sqlite3_bind_int64(stmt, index, stamp.device)
        sqlite3_bind_int64(stmt, index + 1, stamp.inode)
        sqlite3_bind_int64(stmt, index + 2, stamp.size)
        sqlite3_bind_int64(stmt, index + 3, stamp.modifiedNanoseconds)
        sqlite3_bind_int64(stmt, index + 4, stamp.changedNanoseconds)
    }

    private func stampColumns(_ stmt: OpaquePointer, from index: Int32) -> MemoryFileStamp {
        MemoryFileStamp(
            device: sqlite3_column_int64(stmt, index),
            inode: sqlite3_column_int64(stmt, index + 1),
            size: sqlite3_column_int64(stmt, index + 2),
            modifiedNanoseconds: sqlite3_column_int64(stmt, index + 3),
            changedNanoseconds: sqlite3_column_int64(stmt, index + 4)
        )
    }
}
