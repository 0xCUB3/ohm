import CryptoKit
import Darwin
import Foundation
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
        return MemoryFileStamp(st)
    }
}

extension MemoryFileStamp {
    init(_ st: stat) {
        self.init(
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
    public var isOpen: Bool { handle.isOpen }
    /// Finalizes cached statements and closes the connection. The next query reopens lazily.
    public func close() {
        ftsTableCache.removeAll()
        if handle.close() { spy?.recordIndexOperation("close") }
    }
    /// Closes the connection and deletes the index, which the next query starts anew.
    func discard() {
        close()
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: databaseURL.path + suffix)
        }
    }

    // MARK: - Writes

    func addFactColumns() throws {
        guard try handle.scalar("PRAGMA user_version") == 1 else { return }
        try handle.exec(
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
        try transaction {
            for id in Set(ids) {
                try handle.execute(
                    """
                    UPDATE blocks SET hit_count=min(hit_count+1,9223372036854775807), last_used_at=?
                    WHERE id=? AND approved=1 AND muted=0 AND status='current'
                    """, [.real(date.timeIntervalSince1970), .text(id)])
            }
        }
    }

    func usage(id: String, owner: MemoryOwner) throws -> (hits: Int, lastUsedAt: Date?)? {
        try open().rows(
            "SELECT hit_count, last_used_at FROM blocks WHERE id=? AND owner=?", [.text(id), .text(owner.rawValue)]
        ) { (Int($0.number(0)), $0.optionalDate(1)) }.first
    }

    /// Applies file-level changes in one immediate transaction; returns block IDs skipped because another file
    /// already owns them. Zero SQLite I/O in a Private Space.
    @discardableResult
    func applyNoteChanges(_ changes: [NoteIndexChange], isPrivateSpace: Bool) throws -> [String] {
        guard !isPrivateSpace, !changes.isEmpty else { return [] }
        _ = try open()
        spy?.recordIndexOperation("applyNoteChanges:\(changes.count)")
        var conflicts: [String] = []
        try transaction {
            var usage: [String: (Int64, Double?)] = [:]
            for change in changes {
                switch change {
                case .remove(let path):
                    try removeBlocks(file: path, usage: &usage)
                    try handle.execute("DELETE FROM files WHERE path = ?", [.text(path)])
                case .restamp(let path, let stamp):
                    try handle.execute(
                        "UPDATE files SET dev = ?, ino = ?, size = ?, mtime_ns = ?, ctime_ns = ? WHERE path = ?",
                        stamp.values + [.text(path)])
                case .upsert(let path, let stamp, let digest, let note):
                    try removeBlocks(file: path, usage: &usage)
                    if let note, try !insertBlock(note, file: path, revision: digest, usage: usage[note.id]) {
                        // Leave conflicting paths unstamped so a later refresh retries once the conflict resolves.
                        try handle.execute("DELETE FROM files WHERE path = ?", [.text(path)])
                        conflicts.append(note.id)
                    } else {
                        try handle.execute(
                            "INSERT OR REPLACE INTO files(dev, ino, size, mtime_ns, ctime_ns, path, digest) "
                                + "VALUES (?, ?, ?, ?, ?, ?, ?)", stamp.values + [.text(path), .text(digest)])
                    }
                }
            }
        }
        return conflicts
    }

    private func removeBlocks(file: String, usage: inout [String: (Int64, Double?)]) throws {
        let rows = try handle.rows(
            "SELECT rid, owner, title, excerpt, id, hit_count, last_used_at FROM blocks WHERE file = ?", [.text(file)]
        ) {
            (
                rid: $0.number(0), owner: MemoryOwner(rawValue: $0.text(1)), title: $0.text(2), excerpt: $0.text(3),
                id: $0.text(4), usage: ($0.number(5), $0.optionalReal(6))
            )
        }
        for row in rows {
            usage[row.id] = row.usage
            let fts = try ftsTable(for: row.owner)
            try handle.execute(
                "INSERT INTO \(fts)(\(fts), rowid, title, excerpt) VALUES ('delete', ?, ?, ?)",
                [.number(row.rid), .text(row.title), .text(row.excerpt)])
            try handle.execute("DELETE FROM routes WHERE block_id = ?", [.text(row.id)])
            try handle.execute("DELETE FROM blocks WHERE rid = ?", [.number(row.rid)])
        }
    }
    /// Inserts a block, its FTS row, and its routes. Returns `false` when the ID already belongs to another file.
    private func insertBlock(
        _ note: IndexedNote, file: String, revision: String, usage: (hits: Int64, last: Double?)?
    ) throws -> Bool {
        guard try handle.rows("SELECT 1 FROM blocks WHERE id = ?", [.text(note.id)], { _ in true }).isEmpty else {
            return false
        }
        try handle.execute(
            "INSERT INTO blocks(id, owner, file, revision, kind, scope_json, scope_label, title, metadata_json, excerpt, "
                + "token_cost, pin, muted, approved, updated_at, expires_at, hit_count, last_used_at, status, ages_with_use) "
                + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [
                .text(note.id), .text(note.owner.rawValue), .text(file), .text(revision), .text(note.kind.rawValue),
                .text(note.scopeJSON), .text(note.scopeLabel), .text(note.title), .text(note.metadataJSON),
                .text(note.excerpt), .number(Int64(note.tokenCost)), .number(note.pin ? 1 : 0),
                .number(note.muted ? 1 : 0), .number(note.approved ? 1 : 0),
                .real(note.updatedAt.timeIntervalSince1970), .real(note.expiresAt?.timeIntervalSince1970),
                .number(usage?.hits ?? Int64(note.hitCount)), .real(usage?.last), .text(note.status.rawValue),
                .number(note.agesWithUse ? 1 : 0),
            ])
        let rid = handle.lastInsertedID
        let fts = try ftsTable(for: note.owner, create: true)
        try handle.execute(
            "INSERT INTO \(fts)(rowid, title, excerpt) VALUES (?, ?, ?)",
            [.number(rid), .text(note.title), .text(note.excerpt)])
        for route in (note.routes.count > 1 ? Array(Set(note.routes)) : note.routes) {
            try handle.execute(
                "INSERT INTO routes(owner, kind, key, block_id) VALUES (?, ?, ?, ?)",
                [.text(note.owner.rawValue), .text(route.kind), .text(route.key), .text(note.id)])
        }
        return true
    }
    /// Each owner gets its own external-content FTS5 table over `blocks` so BM25 statistics never cross Spaces.
    private func ftsTable(for owner: MemoryOwner, create: Bool = false) throws -> String {
        if let cached = ftsTableCache[owner], !cached.isEmpty { return cached }
        let name = "note_fts_" + MemoryVault.sha256Hex(Data(owner.rawValue.utf8)).prefix(16)
        if try knownFTSTable(for: owner) == nil {
            guard create else { return name }
            try handle.exec(
                "CREATE VIRTUAL TABLE IF NOT EXISTS \(name) USING fts5(title, excerpt, content='blocks', "
                    + "content_rowid='rid', tokenize='porter unicode61 remove_diacritics 2');")
            try handle.execute(
                "INSERT INTO owners(owner, fts) VALUES (?, ?)", [.text(owner.rawValue), .text(name)])
        }
        ftsTableCache[owner] = name
        return name
    }

    // MARK: - Reads

    /// The FTS5 table already created for `owner`, if any. Negative misses are cached as `""`.
    func knownFTSTable(for owner: MemoryOwner) throws -> String? {
        if let cached = ftsTableCache[owner] {
            return cached.isEmpty ? nil : cached
        }
        let name = try open().rows("SELECT fts FROM owners WHERE owner = ?", [.text(owner.rawValue)]) {
            $0.text(0)
        }.first
        ftsTableCache[owner] = name ?? ""
        return name
    }
    /// Every indexed file's stamp and digest, for incremental reconciliation.
    func fileStamps(isPrivateSpace: Bool) throws -> [String: (stamp: MemoryFileStamp, digest: String)] {
        guard !isPrivateSpace else { return [:] }
        let handle = try open()
        spy?.recordIndexOperation("fileStamps")
        var stamps: [String: (stamp: MemoryFileStamp, digest: String)] = [:]
        try handle.forEachRow("SELECT path, dev, ino, size, mtime_ns, ctime_ns, digest FROM files") {
            stamps[$0.text(0)] = (MemoryFileStamp($0, from: 1), $0.text(6))
        }
        return stamps
    }
    /// Earlier indexes lack normalized keys. Backfill once, without re-reading Markdown.
    func addContentKeys() throws {
        guard try handle.scalar("PRAGMA user_version") == 0 else { return }
        let rows = try handle.rows("SELECT owner, id, excerpt FROM blocks") { ($0.text(0), $0.text(1), $0.text(2)) }
        for (owner, id, excerpt) in rows {
            try handle.execute(
                "INSERT INTO routes(owner, kind, key, block_id) VALUES (?, 'content', ?, ?)",
                [.text(owner), .text(MemoryExtractor.key(excerpt)), .text(id)])
        }
        try handle.exec("PRAGMA user_version=1")
    }

    func matchingNote(key: String, owners: [MemoryOwner]) throws -> String? {
        for owner in owners {
            let ids = try open().rows(
                "SELECT block_id FROM routes WHERE owner = ? AND kind = 'content' AND key = ? LIMIT 1",
                [.text(owner.rawValue), .text(key)]
            ) { $0.text(0) }
            if let id = ids.first { return id }
        }
        return nil
    }

    /// The file holding `id`, if the block belongs to one of `owners` (`nil` means any owner).
    func blockFile(id: String, owners: [MemoryOwner]?) throws -> String? {
        guard owners?.isEmpty != true else { return nil }
        let found = try open().rows("SELECT owner, file FROM blocks WHERE id = ?", [.text(id)]) {
            (owner: MemoryOwner(rawValue: $0.text(0)), file: $0.text(1))
        }.first
        return found.flatMap { owners?.contains($0.owner) ?? true ? $0.file : nil }
    }
    func blockRows(owners: [MemoryOwner], approved: Bool?) throws -> [MemoryBlockRow] {
        let filter = approved.map { " AND approved = \($0 ? 1 : 0)" } ?? ""
        return try owners.flatMap { owner in
            try open().rows(
                "SELECT id, file, approved, hit_count, last_used_at FROM blocks WHERE owner = ?\(filter) ORDER BY id",
                [.text(owner.rawValue)]
            ) {
                MemoryBlockRow(
                    id: $0.text(0), owner: owner, file: $0.text(1), approved: $0.flag(2), hitCount: Int($0.number(3)),
                    lastUsedAt: $0.optionalDate(4))
            }
        }
    }

    func briefingCandidates(owners: [MemoryOwner], now: Date) throws -> [MemoryRouteCandidate] {
        try owners.flatMap { owner in
            try open().rows(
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
                """, [.text(owner.rawValue), .real(now.timeIntervalSince1970)]
            ) { candidate($0, owner: owner, reason: .spaceRule, rank: 0) }
        }
    }

    /// Route and lexical candidates for one turn: approved, unmuted, unexpired blocks of `owners` only.
    func routeCandidates(
        owners: [MemoryOwner], keys: [(route: MemoryRouteKey, reason: MemoryDeliveryReceipt.MatchReason)],
        query: String?, now: Date, perKeyLimit: Int = 8, lexicalLimit: Int = 8
    ) throws -> [MemoryRouteCandidate] {
        guard !owners.isEmpty else { return [] }
        let handle = try open()
        var candidates = try batchedRouteCandidates(owners: owners, keys: keys, now: now, perKeyLimit: perKeyLimit)
        let plans = query.map { Self.matchPlans(for: $0, columns: "{title excerpt}") } ?? []
        guard !plans.isEmpty else { return candidates }
        for owner in owners {
            guard let fts = try knownFTSTable(for: owner) else { continue }
            let sql =
                "SELECT \(Self.candidateColumns), bm25(\(fts)) FROM \(fts) JOIN blocks b ON b.rid = \(fts).rowid "
                + "JOIN files f ON f.path = b.file WHERE \(fts) MATCH ?1 AND b.approved = 1 AND b.muted = 0 "
                + "AND b.status='current' AND coalesce(\(Self.effectiveExpiry),1e20) > ?2 ORDER BY bm25(\(fts)) LIMIT \(lexicalLimit)"
            for (tier, plan) in plans.enumerated() {
                let found = try handle.rows(sql, [.text(plan.expression), .real(now.timeIntervalSince1970)]) {
                    candidate($0, owner: owner, reason: .lexicalBM25, rank: $0.real(16) + Double(tier) * 0.25)
                }
                candidates += found
                if !found.isEmpty { break }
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
        owners: [MemoryOwner], keys: [(route: MemoryRouteKey, reason: MemoryDeliveryReceipt.MatchReason)],
        now: Date, perKeyLimit: Int
    ) throws -> [MemoryRouteCandidate] {
        guard !owners.isEmpty, !keys.isEmpty, perKeyLimit > 0 else { return [] }
        var values: [SQLiteHandleBox.Value] = [.real(now.timeIntervalSince1970)]
        values.reserveCapacity(1 + owners.count + keys.count * 2)
        for owner in owners { values.append(.text(owner.rawValue)) }
        for (route, _) in keys {
            values.append(.text(route.kind))
            values.append(.text(route.key))
        }
        // Rows past a key's limit are counted from the raw column bytes, so they allocate no Strings.
        var counts = [Int](repeating: 0, count: owners.count * keys.count)
        var candidates: [MemoryRouteCandidate] = []
        try open().forEachRow(Self.batchedRouteSQL(ownerCount: owners.count, keyCount: keys.count), values) { row in
            guard let owner = owners.firstIndex(where: { row.holds($0.rawValue, in: 0) }),
                let key = keys.firstIndex(where: { row.holds($0.route.kind, in: 1) && row.holds($0.route.key, in: 2) })
            else { return }
            let slot = owner * keys.count + key
            guard counts[slot] < perKeyLimit else { return }
            counts[slot] += 1
            candidates.append(candidate(row, offset: 3, owner: owners[owner], reason: keys[key].reason, rank: 0))
        }
        return candidates
    }
    private func candidate(
        _ row: SQLiteHandleBox.Row, offset: Int32 = 0, owner: MemoryOwner, reason: MemoryDeliveryReceipt.MatchReason,
        rank: Double
    ) -> MemoryRouteCandidate {
        MemoryRouteCandidate(
            id: row.text(offset), owner: owner, file: row.text(offset + 1), title: row.text(offset + 2),
            scopeLabel: row.text(offset + 3), kind: row.text(offset + 4), excerpt: row.text(offset + 5),
            tokenCost: Int(row.number(offset + 6)), pin: row.flag(offset + 7), updatedAt: row.real(offset + 8),
            hitCount: Int(row.number(offset + 9)), stamp: MemoryFileStamp(row, from: offset + 10), reason: reason,
            lexicalRank: rank, expiresAt: row.optionalDate(offset + 15))
    }
}
