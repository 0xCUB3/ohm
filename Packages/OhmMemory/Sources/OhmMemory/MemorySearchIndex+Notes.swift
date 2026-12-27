import CryptoKit
import Darwin
import Foundation
import SQLite3
import Synchronization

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
            device: Int64(st.st_dev), inode: Int64(st.st_ino), size: Int64(st.st_size),
            modifiedNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
            changedNanoseconds: Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec))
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
    var status: MemoryFactStatus = .current
    var agesWithUse = false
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
    var expiresAt: Date?
    var isExternal: Bool = false
    /// True when the caller freshly verified this candidate's stamp, root pin, and symlink status on disk.
    var verifiedOnDisk: Bool = false

    /// Whether the file on disk still matches the stamp this candidate was indexed from.
    func isCurrentOnDisk(rootPrefix: String) -> Bool {
        verifiedOnDisk || MemoryFileStamp.of(path: isExternal ? file : rootPrefix + file) == stamp
    }
}

/// One indexed block row, for listings such as pending approvals.
struct MemoryBlockRow: Sendable {
    let id: String
    let owner: MemoryOwner
    let file: String
    let approved: Bool
    let hitCount: Int
    let lastUsedAt: Date?
}

// MARK: - v2 note index

extension MemorySearchIndex {
    static let effectiveExpiry = """
        CASE WHEN b.ages_with_use = 1 THEN min(coalesce(b.expires_at, 1e20),
            max(b.updated_at, coalesce(b.last_used_at,b.updated_at)) + \(MemoryBlockMetadata.idleLifetime)) ELSE b.expires_at END
        """
    private static let candidateColumns =
        "b.id, b.file, b.title, b.scope_label, b.kind, b.excerpt, b.token_cost, b.pin, b.updated_at, b.hit_count, f.dev, f.ino, f.size, f.mtime_ns, f.ctime_ns, \(effectiveExpiry)"
    private static let batchedRouteSQLCache = Mutex<[Int: String]>([:])
    static let noteSchema = """
        CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, dev INTEGER NOT NULL, ino INTEGER NOT NULL, size INTEGER NOT NULL, mtime_ns INTEGER NOT NULL, ctime_ns INTEGER NOT NULL, digest TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS blocks(rid INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, owner TEXT NOT NULL, file TEXT NOT NULL, revision TEXT NOT NULL, kind TEXT NOT NULL, scope_json TEXT NOT NULL, scope_label TEXT NOT NULL, title TEXT NOT NULL, metadata_json TEXT NOT NULL, excerpt TEXT NOT NULL, token_cost INTEGER NOT NULL, pin INTEGER NOT NULL, muted INTEGER NOT NULL, approved INTEGER NOT NULL, updated_at REAL NOT NULL, expires_at REAL, hit_count INTEGER NOT NULL);
        CREATE INDEX IF NOT EXISTS blocks_file ON blocks(file);
        CREATE INDEX IF NOT EXISTS blocks_owner ON blocks(owner, approved);
        CREATE TABLE IF NOT EXISTS routes(owner TEXT NOT NULL, kind TEXT NOT NULL, key TEXT NOT NULL, block_id TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS routes_lookup ON routes(owner, kind, key);
        CREATE INDEX IF NOT EXISTS routes_block ON routes(block_id);
        CREATE TABLE IF NOT EXISTS owners(owner TEXT PRIMARY KEY, fts TEXT NOT NULL);
        """

    /// Whether a SQLite connection is currently open.
    public var isOpen: Bool { handleBox.pointer != nil }
    /// Finalizes cached statements and closes the connection. The next query reopens lazily.
    public func close() {
        ftsTableCache.removeAll()
        if handleBox.close() { spy?.recordIndexOperation("close") }
    }
    /// Closes the connection and deletes the index, which the next query starts anew.
    func discard() {
        close()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: databaseURL.path + suffix)
        }
    }

    // MARK: - Writes

    func addFactColumns(_ handle: OpaquePointer) throws {
        let version = try queryRows(handle, "PRAGMA user_version", bind: { _ in }, row: { sqlite3_column_int($0, 0) })
        guard version.first == 1 else { return }
        try exec(
            handle,
            """
            ALTER TABLE blocks ADD COLUMN last_used_at REAL;
            ALTER TABLE blocks ADD COLUMN status TEXT NOT NULL DEFAULT 'current';
            ALTER TABLE blocks ADD COLUMN ages_with_use INTEGER NOT NULL DEFAULT 0;
            PRAGMA user_version=2;
            """)
    }

    /// Counters belong to the index. Replacing a file or moving it between owners retains them by ID.
    func recordDelivery(ids: [String], at date: Date) throws {
        guard !ids.isEmpty else { return }
        let handle = try openIfNeeded()
        try inImmediateTransaction(handle) {
            for id in Set(ids) {
                try write(
                    handle,
                    """
                    UPDATE blocks SET hit_count=min(hit_count+1,9223372036854775807), last_used_at=?
                    WHERE id=? AND approved=1 AND muted=0 AND status='current'
                    """
                ) {
                    sqlite3_bind_double($0, 1, date.timeIntervalSince1970)
                    bindText($0, 2, id)
                }
            }
        }
    }

    func usage(id: String, owner: MemoryOwner) throws -> (hits: Int, lastUsedAt: Date?)? {
        try queryRows(
            openIfNeeded(), "SELECT hit_count, last_used_at FROM blocks WHERE id=? AND owner=?",
            bind: {
                bindText($0, 1, id)
                bindText($0, 2, owner.rawValue)
            },
            row: {
                (
                    Int(sqlite3_column_int64($0, 0)),
                    sqlite3_column_type($0, 1) == SQLITE_NULL
                        ? nil : Date(timeIntervalSince1970: sqlite3_column_double($0, 1))
                )
            }
        ).first
    }

    /// Applies file-level changes in one immediate transaction; returns block IDs skipped because another file
    /// already owns them. Zero SQLite I/O in a Private Space.
    @discardableResult
    func applyNoteChanges(_ changes: [NoteIndexChange], isPrivateSpace: Bool) throws -> [String] {
        guard !isPrivateSpace, !changes.isEmpty else { return [] }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("applyNoteChanges:\(changes.count)")
        var conflicts: [String] = []
        try inImmediateTransaction(handle) {
            var usage: [String: (Int, Double?)] = [:]
            for change in changes {
                switch change {
                case .remove(let path):
                    try removeBlocks(handle, file: path, usage: &usage)
                    try write(handle, "DELETE FROM files WHERE path = ?") { bindText($0, 1, path) }
                case .restamp(let path, let stamp):
                    try write(
                        handle, "UPDATE files SET dev = ?, ino = ?, size = ?, mtime_ns = ?, ctime_ns = ? WHERE path = ?"
                    ) {
                        bindStamp($0, stamp, from: 1)
                        bindText($0, 6, path)
                    }
                case .upsert(let path, let stamp, let digest, let note):
                    try removeBlocks(handle, file: path, usage: &usage)
                    if let note, try !insertBlock(handle, note, file: path, revision: digest, usage: usage[note.id]) {
                        // Leave conflicting paths unstamped so a later refresh retries once the conflict resolves.
                        try write(handle, "DELETE FROM files WHERE path = ?") { bindText($0, 1, path) }
                        conflicts.append(note.id)
                    } else {
                        try write(
                            handle,
                            "INSERT OR REPLACE INTO files(dev, ino, size, mtime_ns, ctime_ns, path, digest) "
                                + "VALUES (?, ?, ?, ?, ?, ?, ?)"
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

    private func removeBlocks(_ handle: OpaquePointer, file: String, usage: inout [String: (Int, Double?)]) throws {
        let rows = try queryRows(
            handle, "SELECT rid, owner, title, excerpt, id, hit_count, last_used_at FROM blocks WHERE file = ?",
            bind: { bindText($0, 1, file) },
            row: {
                (
                    sqlite3_column_int64($0, 0), MemoryOwner(rawValue: textColumn($0, 1)),
                    textColumn($0, 2), textColumn($0, 3), textColumn($0, 4), Int(sqlite3_column_int64($0, 5)),
                    sqlite3_column_type($0, 6) == SQLITE_NULL ? nil : sqlite3_column_double($0, 6)
                )
            })
        for (rid, owner, title, excerpt, id, hits, used) in rows {
            usage[id] = (hits, used)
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
    private func insertBlock(
        _ handle: OpaquePointer, _ note: IndexedNote, file: String, revision: String, usage: (Int, Double?)?
    ) throws
        -> Bool
    {
        let existing = try queryRows(
            handle, "SELECT file FROM blocks WHERE id = ?", bind: { bindText($0, 1, note.id) },
            row: { textColumn($0, 0) })
        guard existing.isEmpty else { return false }
        try write(
            handle,
            "INSERT INTO blocks(id, owner, file, revision, kind, scope_json, scope_label, title, metadata_json, excerpt, "
                + "token_cost, pin, muted, approved, updated_at, expires_at, hit_count, last_used_at, status, ages_with_use) "
                + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
        ) { stmt in
            let texts = [
                note.id, note.owner.rawValue, file, revision, note.kind.rawValue,
                note.scopeJSON, note.scopeLabel, note.title, note.metadataJSON, note.excerpt,
            ]
            for (offset, value) in texts.enumerated() { bindText(stmt, Int32(offset + 1), value) }
            sqlite3_bind_int64(stmt, 11, Int64(note.tokenCost))
            sqlite3_bind_int(stmt, 12, note.pin ? 1 : 0)
            sqlite3_bind_int(stmt, 13, note.muted ? 1 : 0)
            sqlite3_bind_int(stmt, 14, note.approved ? 1 : 0)
            sqlite3_bind_double(stmt, 15, note.updatedAt.timeIntervalSince1970)
            if let exp = note.expiresAt {
                sqlite3_bind_double(stmt, 16, exp.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 16)
            }
            sqlite3_bind_int64(stmt, 17, Int64(usage?.0 ?? note.hitCount))
            if let used = usage?.1 { sqlite3_bind_double(stmt, 18, used) } else { sqlite3_bind_null(stmt, 18) }
            bindText(stmt, 19, note.status.rawValue)
            sqlite3_bind_int(stmt, 20, note.agesWithUse ? 1 : 0)
        }
        let rid = sqlite3_last_insert_rowid(handle)
        let fts = try ftsTable(handle, for: note.owner, create: true)
        try write(handle, "INSERT INTO \(fts)(rowid, title, excerpt) VALUES (?, ?, ?)") {
            sqlite3_bind_int64($0, 1, rid)
            bindText($0, 2, note.title)
            bindText($0, 3, note.excerpt)
        }
        for route in (note.routes.count > 1 ? Array(Set(note.routes)) : note.routes) {
            try write(handle, "INSERT INTO routes(owner, kind, key, block_id) VALUES (?, ?, ?, ?)") {
                bindText($0, 1, note.owner.rawValue)
                bindText($0, 2, route.kind)
                bindText($0, 3, route.key)
                bindText($0, 4, note.id)
            }
        }
        return true
    }
    /// Each owner gets its own external-content FTS5 table over `blocks` so BM25 statistics never cross Spaces.
    private func ftsTable(_ handle: OpaquePointer, for owner: MemoryOwner, create: Bool = false) throws -> String {
        if let cached = ftsTableCache[owner], !cached.isEmpty { return cached }
        let name = "note_fts_" + MemoryVault.sha256Hex(Data(owner.rawValue.utf8)).prefix(16)
        if try knownFTSTable(handle, for: owner) == nil {
            guard create else { return name }
            try exec(
                handle,
                "CREATE VIRTUAL TABLE IF NOT EXISTS \(name) USING fts5(title, excerpt, content='blocks', "
                    + "content_rowid='rid', tokenize='porter unicode61 remove_diacritics 2');")
            try write(handle, "INSERT INTO owners(owner, fts) VALUES (?, ?)") {
                bindText($0, 1, owner.rawValue)
                bindText($0, 2, name)
            }
        }
        ftsTableCache[owner] = name
        return name
    }

    // MARK: - Reads

    /// The FTS5 table already created for `owner`, if any. Negative misses are cached as `""`.
    func knownFTSTable(_ handle: OpaquePointer, for owner: MemoryOwner) throws -> String? {
        if let cached = ftsTableCache[owner] {
            return cached.isEmpty ? nil : cached
        }
        let name = try queryRows(
            handle, "SELECT fts FROM owners WHERE owner = ?", bind: { bindText($0, 1, owner.rawValue) },
            row: { textColumn($0, 0) }
        ).first
        ftsTableCache[owner] = name ?? ""
        return name
    }
    /// Every indexed file's stamp and digest, for incremental reconciliation.
    func fileStamps(isPrivateSpace: Bool) throws -> [String: (stamp: MemoryFileStamp, digest: String)] {
        guard !isPrivateSpace else { return [:] }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("fileStamps")
        let stmt = try preparedStatement(handle, "SELECT path, dev, ino, size, mtime_ns, ctime_ns, digest FROM files")
        defer { sqlite3_reset(stmt) }
        var stamps: [String: (stamp: MemoryFileStamp, digest: String)] = [:]
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_ROW {
                let path = textColumn(stmt, 0)
                if stamps[path] == nil {
                    stamps[path] = (stamp: stampColumns(stmt, from: 1), digest: textColumn(stmt, 6))
                }
            } else if code == SQLITE_DONE {
                return stamps
            } else {
                throw MemorySearchIndexError.sqlite(code: code, message: String(cString: sqlite3_errmsg(handle)))
            }
        }
    }
    /// Earlier indexes lack normalized keys. Backfill once, without re-reading Markdown.
    func addContentKeys(_ handle: OpaquePointer) throws {
        let version = try queryRows(handle, "PRAGMA user_version", bind: { _ in }, row: { sqlite3_column_int($0, 0) })
        guard version.first == 0 else { return }
        let rows = try queryRows(
            handle, "SELECT owner, id, excerpt FROM blocks", bind: { _ in },
            row: {
                (textColumn($0, 0), textColumn($0, 1), textColumn($0, 2))
            })
        for (owner, id, excerpt) in rows {
            try write(handle, "INSERT INTO routes(owner, kind, key, block_id) VALUES (?, 'content', ?, ?)") {
                bindText($0, 1, owner)
                bindText($0, 2, MemoryExtractor.key(excerpt))
                bindText($0, 3, id)
            }
        }
        try exec(handle, "PRAGMA user_version=1")
    }

    func matchingNote(key: String, owners: [MemoryOwner]) throws -> String? {
        let handle = try openIfNeeded()
        for owner in owners {
            let ids = try queryRows(
                handle,
                "SELECT block_id FROM routes WHERE owner = ? AND kind = 'content' AND key = ? LIMIT 1",
                bind: {
                    bindText($0, 1, owner.rawValue)
                    bindText($0, 2, key)
                }, row: { textColumn($0, 0) })
            if let id = ids.first { return id }
        }
        return nil
    }

    /// The file holding `id`, if the block belongs to one of `owners` (`nil` means any owner).
    func blockFile(id: String, owners: [MemoryOwner]?) throws -> String? {
        guard owners?.isEmpty != true else { return nil }
        let handle = try openIfNeeded()
        let stmt = try preparedStatement(handle, "SELECT owner, file FROM blocks WHERE id = ?")
        defer { reset(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let owner = MemoryOwner(rawValue: textColumn(stmt, 0))
        return owners.map { $0.contains(owner) } ?? true ? textColumn(stmt, 1) : nil
    }
    func blockRows(owners: [MemoryOwner], approved: Bool?) throws -> [MemoryBlockRow] {
        guard !owners.isEmpty else { return [] }
        let handle = try openIfNeeded()
        let filter = approved.map { " AND approved = \($0 ? 1 : 0)" } ?? ""
        var rows: [MemoryBlockRow] = []
        for owner in owners {
            rows += try queryRows(
                handle,
                "SELECT id, file, approved, hit_count, last_used_at FROM blocks WHERE owner = ?\(filter) ORDER BY id",
                bind: { bindText($0, 1, owner.rawValue) },
                row: {
                    MemoryBlockRow(
                        id: textColumn($0, 0), owner: owner, file: textColumn($0, 1),
                        approved: sqlite3_column_int($0, 2) != 0, hitCount: Int(sqlite3_column_int64($0, 3)),
                        lastUsedAt: sqlite3_column_type($0, 4) == SQLITE_NULL
                            ? nil : Date(timeIntervalSince1970: sqlite3_column_double($0, 4)))
                })
        }
        return rows
    }

    func briefingCandidates(owners: [MemoryOwner], now: Date) throws -> [MemoryRouteCandidate] {
        let handle = try openIfNeeded()
        return try owners.flatMap { owner in
            try queryRows(
                handle,
                """
                SELECT \(Self.candidateColumns) FROM blocks b JOIN files f ON f.path=b.file
                WHERE b.owner=? AND b.approved=1 AND b.muted=0 AND b.status='current'
                AND coalesce(\(Self.effectiveExpiry),1e20)>?
                AND (b.pin=1 OR coalesce(json_extract(b.metadata_json,'$.category'),
                    CASE b.kind WHEN 'fact' THEN 'profile' WHEN 'rule' THEN 'preference'
                    WHEN 'preference' THEN 'preference' WHEN 'convention' THEN 'project' END)
                    IN ('profile','preference','project'))
                AND (json_type(b.scope_json,'$.global') IS NOT NULL OR json_type(b.scope_json,'$.space') IS NOT NULL OR b.pin=1)
                ORDER BY b.pin DESC,b.updated_at DESC,b.id LIMIT 64
                """,
                bind: {
                    bindText($0, 1, owner.rawValue)
                    sqlite3_bind_double($0, 2, now.timeIntervalSince1970)
                }, row: { candidate($0, owner: owner, reason: .spaceRule, rank: 0) })
        }
    }

    /// Route and lexical candidates for one turn: approved, unmuted, unexpired blocks of `owners` only.
    func routeCandidates(
        owners: [MemoryOwner], keys: [(route: MemoryRouteKey, reason: MemoryDeliveryReceipt.MatchReason)],
        query: String?, now: Date, perKeyLimit: Int = 8, lexicalLimit: Int = 8
    ) throws -> [MemoryRouteCandidate] {
        guard !owners.isEmpty else { return [] }
        let handle = try openIfNeeded()
        let nowSeconds = now.timeIntervalSince1970
        var candidates = try batchedRouteCandidates(
            handle, owners: owners, keys: keys, nowSeconds: nowSeconds, perKeyLimit: perKeyLimit)
        let plans = query.map { Self.matchPlans(for: $0, columns: "{title excerpt}") } ?? []
        guard !plans.isEmpty else { return candidates }
        for owner in owners {
            let fts: String
            if let cached = ftsTableCache[owner] {
                guard !cached.isEmpty else { continue }
                fts = cached
            } else {
                guard let resolved = try knownFTSTable(handle, for: owner) else { continue }
                fts = resolved
            }
            let lexical = try preparedStatement(
                handle,
                "SELECT \(Self.candidateColumns), bm25(\(fts)) FROM \(fts) JOIN blocks b ON b.rid = \(fts).rowid "
                    + "JOIN files f ON f.path = b.file WHERE \(fts) MATCH ?1 AND b.approved = 1 AND b.muted = 0 "
                    + "AND b.status='current' AND coalesce(\(Self.effectiveExpiry),1e20) > ?2 ORDER BY bm25(\(fts)) LIMIT \(lexicalLimit)"
            )
            defer { reset(lexical) }
            for (tierIndex, plan) in plans.enumerated() {
                sqlite3_reset(lexical)
                bindText(lexical, 1, plan.expression)
                sqlite3_bind_double(lexical, 2, nowSeconds)
                let tierPenalty = Double(tierIndex) * 0.25
                var found = false
                while sqlite3_step(lexical) == SQLITE_ROW {
                    candidates.append(
                        candidate(
                            lexical, owner: owner, reason: .lexicalBM25,
                            rank: sqlite3_column_double(lexical, 16) + tierPenalty))
                    found = true
                }
                if found { break }
            }
        }
        return candidates
    }
    private static func batchedRouteSQL(ownerCount: Int, keyCount: Int) -> String {
        let cacheKey = (ownerCount << 16) | keyCount
        return batchedRouteSQLCache.withLock { cache in
            if let existing = cache[cacheKey] { return existing }
            let ownerPlaceholders = (0..<ownerCount).map { "?\(2 + $0)" }.joined(separator: ", ")
            let keyBase = 2 + ownerCount
            let keyPlaceholders = (0..<keyCount)
                .map { "(?\(keyBase + $0 * 2), ?\(keyBase + $0 * 2 + 1))" }
                .joined(separator: ", ")
            let sql =
                "SELECT r.owner, r.kind, r.key, \(candidateColumns) "
                + "FROM routes r JOIN blocks b ON b.id = r.block_id AND b.owner = r.owner "
                + "JOIN files f ON f.path = b.file "
                + "WHERE r.owner IN (\(ownerPlaceholders)) "
                + "AND (r.kind, r.key) IN (\(keyPlaceholders)) "
                + "AND b.approved = 1 AND b.muted = 0 AND b.status='current' AND coalesce(\(effectiveExpiry),1e20) > ?1 "
                + "ORDER BY b.pin DESC, b.updated_at DESC, b.id"
            cache[cacheKey] = sql
            return sql
        }
    }

    private func batchedRouteCandidates(
        _ handle: OpaquePointer,
        owners: [MemoryOwner],
        keys: [(route: MemoryRouteKey, reason: MemoryDeliveryReceipt.MatchReason)],
        nowSeconds: Double,
        perKeyLimit: Int
    ) throws -> [MemoryRouteCandidate] {
        guard !owners.isEmpty, !keys.isEmpty, perKeyLimit > 0 else { return [] }
        let sql = Self.batchedRouteSQL(ownerCount: owners.count, keyCount: keys.count)
        let stmt = try preparedStatement(handle, sql)
        defer { reset(stmt) }
        let keyBase = 2 + owners.count
        sqlite3_bind_double(stmt, 1, nowSeconds)
        for (ownerOffset, owner) in owners.enumerated() {
            bindText(stmt, Int32(2 + ownerOffset), owner.rawValue)
        }
        for (keyOffset, entry) in keys.enumerated() {
            let kindParam = Int32(keyBase + keyOffset * 2)
            bindText(stmt, kindParam, entry.route.kind)
            bindText(stmt, kindParam + 1, entry.route.key)
        }
        // Track per-(owner, route) counts using raw column bytes so skipped rows allocate zero Strings or dicts.
        var counts = [Int](repeating: 0, count: owners.count * keys.count)
        let keyCount = keys.count
        var candidates: [MemoryRouteCandidate] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let ownerIdx = owners.firstIndex(where: { columnMatches(stmt, col: 0, $0.rawValue) }),
                let keyIdx = keys.firstIndex(where: {
                    columnMatches(stmt, col: 1, $0.route.kind) && columnMatches(stmt, col: 2, $0.route.key)
                })
            else { continue }
            let slot = ownerIdx * keyCount + keyIdx
            guard counts[slot] < perKeyLimit else { continue }
            counts[slot] += 1
            candidates.append(candidate(stmt, offset: 3, owner: owners[ownerIdx], reason: keys[keyIdx].reason, rank: 0))
        }
        return candidates
    }
    private func columnMatches(_ stmt: OpaquePointer, col: Int32, _ value: String) -> Bool {
        let byteCount = Int(sqlite3_column_bytes(stmt, col))
        guard let ptr = sqlite3_column_text(stmt, col) else { return byteCount == 0 && value.isEmpty }
        return value.utf8.withContiguousStorageIfAvailable { buffer in
            buffer.count == byteCount && (byteCount == 0 || memcmp(ptr, buffer.baseAddress, byteCount) == 0)
        } ?? (String(cString: ptr) == value)
    }
    private func candidate(
        _ stmt: OpaquePointer, offset: Int32 = 0, owner: MemoryOwner, reason: MemoryDeliveryReceipt.MatchReason,
        rank: Double
    ) -> MemoryRouteCandidate {
        MemoryRouteCandidate(
            id: textColumn(stmt, offset), owner: owner, file: textColumn(stmt, offset + 1),
            title: textColumn(stmt, offset + 2), scopeLabel: textColumn(stmt, offset + 3),
            kind: textColumn(stmt, offset + 4), excerpt: textColumn(stmt, offset + 5),
            tokenCost: Int(sqlite3_column_int64(stmt, offset + 6)),
            pin: sqlite3_column_int(stmt, offset + 7) != 0,
            updatedAt: sqlite3_column_double(stmt, offset + 8),
            hitCount: Int(sqlite3_column_int64(stmt, offset + 9)),
            stamp: stampColumns(stmt, from: offset + 10), reason: reason, lexicalRank: rank,
            expiresAt: sqlite3_column_type(stmt, offset + 15) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, offset + 15)))
    }

    // MARK: - Statement helpers

    private func reset(_ stmt: OpaquePointer) {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
    }
    private func bindStamp(_ stmt: OpaquePointer, _ stamp: MemoryFileStamp, from index: Int32) {
        sqlite3_bind_int64(stmt, index, stamp.device)
        sqlite3_bind_int64(stmt, index + 1, stamp.inode)
        sqlite3_bind_int64(stmt, index + 2, stamp.size)
        sqlite3_bind_int64(stmt, index + 3, stamp.modifiedNanoseconds)
        sqlite3_bind_int64(stmt, index + 4, stamp.changedNanoseconds)
    }
    private func stampColumns(_ stmt: OpaquePointer, from index: Int32) -> MemoryFileStamp {
        MemoryFileStamp(
            device: sqlite3_column_int64(stmt, index), inode: sqlite3_column_int64(stmt, index + 1),
            size: sqlite3_column_int64(stmt, index + 2), modifiedNanoseconds: sqlite3_column_int64(stmt, index + 3),
            changedNanoseconds: sqlite3_column_int64(stmt, index + 4))
    }
}
