import Foundation
import SQLite3

/// Disposable SQLite FTS5 search index and per-root file manifest for linked external note folders.
/// Stores only metadata, a bounded secret-scrubbed preview excerpt, and the contentless FTS5 inverted index
/// so full note bodies are never duplicated on disk.
final class ExternalFolderIndex {
    // MARK: - Types

    struct RootRecord: Sendable, Equatable {
        let root: String
        let device: Int64
        let inode: UInt64
        let label: String
        let lastScanNanoseconds: Int64
    }

    struct FileRecord: Sendable, Equatable {
        let id: String
        let root: String
        let path: String
        let folderLabel: String
        let title: String
        let excerpt: String
        let stamp: MemoryFileStamp
    }

    struct SearchHit: Sendable, Equatable {
        let file: FileRecord
        let rank: Double
    }

    /// A file as it was just read, with the text that only the search index takes.
    struct UpsertItem: Sendable {
        let file: FileRecord
        let body: String
    }

    // MARK: - Static Variables

    private static let schema = """
        CREATE TABLE IF NOT EXISTS ext_roots (
            root TEXT PRIMARY KEY,
            device INTEGER NOT NULL,
            inode INTEGER NOT NULL,
            label TEXT NOT NULL,
            last_scan_ns INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS ext_files (
            rid INTEGER PRIMARY KEY,
            id TEXT NOT NULL UNIQUE,
            root TEXT NOT NULL,
            path TEXT NOT NULL UNIQUE,
            folder_label TEXT NOT NULL,
            title TEXT NOT NULL,
            excerpt TEXT NOT NULL,
            dev INTEGER NOT NULL,
            ino INTEGER NOT NULL,
            size INTEGER NOT NULL,
            mtime_ns INTEGER NOT NULL,
            ctime_ns INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS ext_files_root ON ext_files(root);
        CREATE INDEX IF NOT EXISTS ext_files_updated ON ext_files(mtime_ns DESC, id DESC);
        CREATE VIRTUAL TABLE IF NOT EXISTS ext_fts USING fts5(
            title,
            body,
            content='',
            contentless_delete=1,
            tokenize='porter unicode61 remove_diacritics 2'
        );
        """

    private static let fileColumns =
        "f.id, f.root, f.path, f.folder_label, f.title, f.excerpt, f.dev, f.ino, f.size, f.mtime_ns, f.ctime_ns"

    // MARK: - Variables

    let databaseURL: URL?
    private let handle = SQLiteHandleBox()

    var hasOpenOrExistingDatabase: Bool {
        handle.isOpen || databaseURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    // MARK: - Initializers

    init(databaseURL: URL? = nil) {
        self.databaseURL = databaseURL?.standardizedFileURL
    }

    // MARK: - Actions - Lifecycle

    @discardableResult
    func close() -> Bool { handle.close() }

    private func open() throws -> SQLiteHandleBox {
        if handle.isOpen { return handle }
        if let parent = databaseURL?.deletingLastPathComponent(),
            !FileManager.default.fileExists(atPath: parent.path)
        {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try handle.connect(
            to: databaseURL?.path ?? ":memory:",
            flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        do {
            try handle.exec("PRAGMA busy_timeout=5000")
            if databaseURL != nil {
                try handle.exec(
                    "PRAGMA checkpoint_fullfsync=OFF; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL")
            }
            try handle.exec(Self.schema)
        } catch {
            handle.close()
            throw error
        }
        return handle
    }

    // MARK: - Actions - Reads

    func rootRecord(for root: String) throws -> RootRecord? {
        try open().rows(
            "SELECT root, device, inode, label, last_scan_ns FROM ext_roots WHERE root = ?1", [.text(root)]
        ) {
            RootRecord(
                root: $0.text(0), device: $0.number(1), inode: UInt64(bitPattern: $0.number(2)), label: $0.text(3),
                lastScanNanoseconds: $0.number(4))
        }.first
    }

    /// Returns every indexed file's stamp under `root` keyed by path for incremental reconciliation.
    func manifestStamps(for root: String) throws -> [String: MemoryFileStamp] {
        var stamps: [String: MemoryFileStamp] = [:]
        try open().forEachRow(
            "SELECT path, dev, ino, size, mtime_ns, ctime_ns FROM ext_files WHERE root = ?1", [.text(root)]
        ) { stamps[$0.text(0)] = MemoryFileStamp($0, from: 1) }
        return stamps
    }

    func search(query: String, roots: [String], limit: Int) throws -> [SearchHit] {
        guard limit > 0, !roots.isEmpty else { return [] }
        let sql = """
            SELECT \(Self.fileColumns), bm25(ext_fts, 3.0, 1.0)
            FROM ext_fts JOIN ext_files f ON f.rid = ext_fts.rowid
            WHERE ext_fts MATCH ? AND f.root IN (\(Self.placeholders(roots)))
            ORDER BY bm25(ext_fts, 3.0, 1.0), f.id DESC LIMIT ?
            """
        let plans = MemorySearchIndex.matchPlans(for: query, columns: "{title body}")
        for (tier, plan) in plans.enumerated() {
            let hits = try open().rows(
                sql, [.text(plan.expression)] + roots.map { .text($0) } + [.number(Int64(limit))]
            ) { SearchHit(file: Self.file($0), rank: $0.real(11) + Double(tier) * 0.25) }
            if !hits.isEmpty { return hits }
        }
        return []
    }

    func listFiles(roots: [String], limit: Int) throws -> [FileRecord] {
        guard limit > 0, !roots.isEmpty else { return [] }
        return try open().rows(
            """
            SELECT \(Self.fileColumns) FROM ext_files f WHERE f.root IN (\(Self.placeholders(roots)))
            ORDER BY f.mtime_ns DESC, f.id DESC LIMIT ?
            """, roots.map { .text($0) } + [.number(Int64(limit))], Self.file)
    }

    func file(id: String, roots: [String]) throws -> FileRecord? {
        guard !roots.isEmpty else { return nil }
        return try open().rows(
            "SELECT \(Self.fileColumns) FROM ext_files f WHERE f.id = ? AND f.root IN (\(Self.placeholders(roots)))",
            [.text(id)] + roots.map { .text($0) }, Self.file
        ).first
    }

    private static func placeholders(_ values: [String]) -> String {
        values.map { _ in "?" }.joined(separator: ",")
    }

    private static func file(_ row: SQLiteHandleBox.Row) -> FileRecord {
        FileRecord(
            id: row.text(0), root: row.text(1), path: row.text(2), folderLabel: row.text(3), title: row.text(4),
            excerpt: row.text(5), stamp: MemoryFileStamp(row, from: 6))
    }

    // MARK: - Actions - Writes

    /// Removes files, or everything under a folder, then adds or replaces others, and notes the root's last scan, all
    /// or nothing.
    func apply(
        removals: [(root: String, path: String)], upserts: [UpsertItem], scanned root: RootRecord? = nil
    ) throws {
        try open().transaction {
            for (root, path) in removals {
                // "0" is the character after "/", so the range is all that lies under the folder. The plus sign keeps
                // SQLite from going through every file of the root to find it.
                try removeFiles(
                    where: "+root = ?1 AND (path = ?2 OR (path >= ?3 AND path < ?4))",
                    [.text(root), .text(path), .text(path + "/"), .text(path + "0")])
            }
            for item in upserts { try upsert(item) }
            guard let root else { return }
            try handle.execute(
                "INSERT OR REPLACE INTO ext_roots(root, device, inode, label, last_scan_ns) VALUES (?, ?, ?, ?, ?)",
                [
                    .text(root.root), .number(root.device), .number(Int64(bitPattern: root.inode)), .text(root.label),
                    .number(root.lastScanNanoseconds),
                ])
        }
    }

    /// Forgets every root that isn't in `activeRoots`, with its files.
    func pruneInactiveRoots(keeping activeRoots: Set<String>) throws {
        let stored = try open().rows("SELECT root FROM ext_roots UNION SELECT DISTINCT root FROM ext_files") {
            $0.text(0)
        }
        let stale = stored.filter { !activeRoots.contains($0) }
        guard !stale.isEmpty else { return }
        try handle.transaction { for root in stale { try deleteRoot(root) } }
    }

    func removeRoot(_ root: String) throws { try open().transaction { try deleteRoot(root) } }

    private func deleteRoot(_ root: String) throws {
        try removeFiles(where: "root = ?1", [.text(root)])
        try handle.execute("DELETE FROM ext_roots WHERE root = ?1", [.text(root)])
    }

    private func upsert(_ item: UpsertItem) throws {
        let file = item.file
        try removeFiles(where: "path = ?1", [.text(file.path)])
        try handle.execute(
            """
            INSERT INTO ext_files(id, root, path, folder_label, title, excerpt, dev, ino, size, mtime_ns, ctime_ns)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(file.id), .text(file.root), .text(file.path), .text(file.folderLabel), .text(file.title),
                .text(file.excerpt),
            ] + file.stamp.values)
        try handle.execute(
            "INSERT INTO ext_fts(rowid, title, body) VALUES (?, ?, ?)",
            [.number(handle.lastInsertedID), .text(file.title), .text(item.body)])
    }

    private func removeFiles(where condition: String, _ values: [SQLiteHandleBox.Value]) throws {
        for rid in try handle.rows("SELECT rid FROM ext_files WHERE \(condition)", values, { $0.number(0) }) {
            try handle.execute("DELETE FROM ext_fts WHERE rowid = ?1", [.number(rid)])
            try handle.execute("DELETE FROM ext_files WHERE rid = ?1", [.number(rid)])
        }
    }
}
