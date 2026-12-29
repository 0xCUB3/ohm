import Foundation
import SQLite3

/// Disposable SQLite FTS5 search index and per-root file manifest for linked external note folders.
/// Stores only metadata, a bounded secret-scrubbed preview excerpt, and the contentless FTS5 inverted index
/// so full note bodies are never duplicated on disk.
final class ExternalFolderIndex {
    // MARK: - Types

    enum IndexError: Error, Sendable, Equatable {
        case sqlite(code: Int32, message: String)
    }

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

    struct UpsertItem: Sendable {
        let id: String
        let root: String
        let path: String
        let folderLabel: String
        let title: String
        let excerpt: String
        let body: String
        let stamp: MemoryFileStamp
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
        "id, root, path, folder_label, title, excerpt, dev, ino, size, mtime_ns, ctime_ns"

    // MARK: - Variables

    let databaseURL: URL?
    private let handleBox = SQLiteHandleBox()
    private var isContentlessDeleteSupported = true

    // MARK: - Initializers

    init(databaseURL: URL? = nil) {
        self.databaseURL = databaseURL?.standardizedFileURL
    }

    var hasOpenOrExistingDatabase: Bool {
        if handleBox.pointer != nil { return true }
        guard let databaseURL else { return false }
        return FileManager.default.fileExists(atPath: databaseURL.path)
    }

    // MARK: - Actions - Lifecycle

    @discardableResult
    func close() -> Bool {
        handleBox.close()
    }

    // MARK: - Actions - Reads

    func rootRecord(for root: String) throws -> RootRecord? {
        let handle = try openIfNeeded()
        return try queryRows(
            handle,
            "SELECT root, device, inode, label, last_scan_ns FROM ext_roots WHERE root = ?1",
            bind: { bindText($0, 1, root) },
            row: { stmt in
                RootRecord(
                    root: textColumn(stmt, 0),
                    device: sqlite3_column_int64(stmt, 1),
                    inode: UInt64(bitPattern: sqlite3_column_int64(stmt, 2)),
                    label: textColumn(stmt, 3),
                    lastScanNanoseconds: sqlite3_column_int64(stmt, 4))
            }
        ).first
    }

    /// Returns every indexed file's stamp under `root` keyed by path for incremental reconciliation.
    func manifestStamps(for root: String) throws -> [String: MemoryFileStamp] {
        let handle = try openIfNeeded()
        let rows = try queryRows(
            handle,
            "SELECT path, dev, ino, size, mtime_ns, ctime_ns FROM ext_files WHERE root = ?1",
            bind: { bindText($0, 1, root) },
            row: { stmt in
                (
                    textColumn(stmt, 0),
                    MemoryFileStamp(
                        device: sqlite3_column_int64(stmt, 1),
                        inode: sqlite3_column_int64(stmt, 2),
                        size: sqlite3_column_int64(stmt, 3),
                        modifiedNanoseconds: sqlite3_column_int64(stmt, 4),
                        changedNanoseconds: sqlite3_column_int64(stmt, 5))
                )
            })
        var stamps: [String: MemoryFileStamp] = [:]
        stamps.reserveCapacity(rows.count)
        for (path, stamp) in rows { stamps[path] = stamp }
        return stamps
    }

    func fileCount(for roots: [String]? = nil) throws -> Int {
        let handle = try openIfNeeded()
        if let roots {
            guard !roots.isEmpty else { return 0 }
            let placeholders = (0..<roots.count).map { "?\($0 + 1)" }.joined(separator: ", ")
            return try queryRows(
                handle,
                "SELECT COUNT(*) FROM ext_files WHERE root IN (\(placeholders))",
                bind: { stmt in
                    for (index, root) in roots.enumerated() {
                        bindText(stmt, Int32(index + 1), root)
                    }
                },
                row: { Int(sqlite3_column_int64($0, 0)) }
            ).first ?? 0
        }
        return try queryRows(
            handle, "SELECT COUNT(*) FROM ext_files", bind: { _ in },
            row: { Int(sqlite3_column_int64($0, 0)) }
        ).first ?? 0
    }

    func search(query: String, roots: [String], limit: Int) throws -> [SearchHit] {
        guard limit > 0, !roots.isEmpty else { return [] }
        let plans = MemorySearchIndex.matchPlans(for: query, columns: "{title body}")
        guard !plans.isEmpty else { return [] }
        let handle = try openIfNeeded()
        let rootPlaceholders = (0..<roots.count).map { "?\($0 + 2)" }.joined(separator: ", ")
        let limitParam = Int32(roots.count + 2)
        let sql = """
            SELECT \(Self.fileColumns.split(separator: ",").map { "f." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")),
                   bm25(ext_fts, 3.0, 1.0)
            FROM ext_fts
            JOIN ext_files f ON f.rid = ext_fts.rowid
            WHERE ext_fts MATCH ?1 AND f.root IN (\(rootPlaceholders))
            ORDER BY bm25(ext_fts, 3.0, 1.0), f.id DESC
            LIMIT ?\(limitParam)
            """
        for (tierIndex, plan) in plans.enumerated() {
            let tierPenalty = Double(tierIndex) * 0.25
            let rows = try queryRows(
                handle, sql,
                bind: { stmt in
                    bindText(stmt, 1, plan.expression)
                    for (index, root) in roots.enumerated() {
                        bindText(stmt, Int32(index + 2), root)
                    }
                    sqlite3_bind_int(stmt, limitParam, Int32(limit))
                },
                row: { stmt in
                    SearchHit(
                        file: Self.fileRecord(from: stmt, startColumn: 0),
                        rank: sqlite3_column_double(stmt, 11) + tierPenalty)
                })
            if !rows.isEmpty { return rows }
        }
        return []
    }

    func listFiles(roots: [String], limit: Int) throws -> [FileRecord] {
        guard limit > 0, !roots.isEmpty else { return [] }
        let handle = try openIfNeeded()
        let rootPlaceholders = (0..<roots.count).map { "?\($0 + 1)" }.joined(separator: ", ")
        let limitParam = Int32(roots.count + 1)
        let sql = """
            SELECT \(Self.fileColumns)
            FROM ext_files
            WHERE root IN (\(rootPlaceholders))
            ORDER BY mtime_ns DESC, id DESC
            LIMIT ?\(limitParam)
            """
        return try queryRows(
            handle, sql,
            bind: { stmt in
                for (index, root) in roots.enumerated() {
                    bindText(stmt, Int32(index + 1), root)
                }
                sqlite3_bind_int(stmt, limitParam, Int32(limit))
            },
            row: { Self.fileRecord(from: $0, startColumn: 0) })
    }

    func file(id: String, roots: [String]) throws -> FileRecord? {
        guard !roots.isEmpty else { return nil }
        let handle = try openIfNeeded()
        let rootPlaceholders = (0..<roots.count).map { "?\($0 + 2)" }.joined(separator: ", ")
        let sql = """
            SELECT \(Self.fileColumns)
            FROM ext_files
            WHERE id = ?1 AND root IN (\(rootPlaceholders))
            LIMIT 1
            """
        return try queryRows(
            handle, sql,
            bind: { stmt in
                bindText(stmt, 1, id)
                for (index, root) in roots.enumerated() {
                    bindText(stmt, Int32(index + 2), root)
                }
            },
            row: { Self.fileRecord(from: $0, startColumn: 0) }
        ).first
    }

    // MARK: - Mutators

    func inTransaction(_ body: () throws -> Void) throws {
        let handle = try openIfNeeded()
        try exec(handle, "BEGIN IMMEDIATE;")
        do {
            try body()
            try exec(handle, "COMMIT;")
        } catch {
            try? exec(handle, "ROLLBACK;")
            throw error
        }
    }

    func upsertRoot(_ record: RootRecord) throws {
        let handle = try openIfNeeded()
        try write(
            handle,
            """
            INSERT INTO ext_roots(root, device, inode, label, last_scan_ns)
            VALUES (?1, ?2, ?3, ?4, ?5)
            ON CONFLICT(root) DO UPDATE SET
                device = excluded.device,
                inode = excluded.inode,
                label = excluded.label,
                last_scan_ns = excluded.last_scan_ns
            """
        ) { stmt in
            bindText(stmt, 1, record.root)
            sqlite3_bind_int64(stmt, 2, record.device)
            sqlite3_bind_int64(stmt, 3, Int64(bitPattern: record.inode))
            bindText(stmt, 4, record.label)
            sqlite3_bind_int64(stmt, 5, record.lastScanNanoseconds)
        }
    }

    func upsertFile(_ item: UpsertItem) throws {
        let handle = try openIfNeeded()
        try deleteFileRows(handle, matchingPath: item.path)
        try write(
            handle,
            """
            INSERT INTO ext_files(id, root, path, folder_label, title, excerpt, dev, ino, size, mtime_ns, ctime_ns)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
            """
        ) { stmt in
            bindText(stmt, 1, item.id)
            bindText(stmt, 2, item.root)
            bindText(stmt, 3, item.path)
            bindText(stmt, 4, item.folderLabel)
            bindText(stmt, 5, item.title)
            bindText(stmt, 6, item.excerpt)
            sqlite3_bind_int64(stmt, 7, item.stamp.device)
            sqlite3_bind_int64(stmt, 8, item.stamp.inode)
            sqlite3_bind_int64(stmt, 9, item.stamp.size)
            sqlite3_bind_int64(stmt, 10, item.stamp.modifiedNanoseconds)
            sqlite3_bind_int64(stmt, 11, item.stamp.changedNanoseconds)
        }
        let rid = sqlite3_last_insert_rowid(handle)
        try write(handle, "INSERT INTO ext_fts(rowid, title, body) VALUES (?1, ?2, ?3)") { stmt in
            sqlite3_bind_int64(stmt, 1, rid)
            bindText(stmt, 2, item.title)
            bindText(stmt, 3, item.body)
        }
    }

    func removeFile(path: String) throws {
        let handle = try openIfNeeded()
        try deleteFileRows(handle, matchingPath: path)
    }

    /// Removes `path` itself and any indexed descendants under `path/`.
    func removePathOrSubtree(path: String, root: String) throws {
        let handle = try openIfNeeded()
        let prefix = path.hasSuffix("/") ? path : path + "/"
        let escapedPrefix = Self.escapeLike(prefix) + "%"
        let rids = try queryRows(
            handle,
            "SELECT rid FROM ext_files WHERE root = ?1 AND (path = ?2 OR path LIKE ?3 ESCAPE '\\')",
            bind: { stmt in
                bindText(stmt, 1, root)
                bindText(stmt, 2, path)
                bindText(stmt, 3, escapedPrefix)
            },
            row: { sqlite3_column_int64($0, 0) })
        guard !rids.isEmpty else { return }
        for rid in rids {
            try deleteFTSRow(handle, rid: rid)
            try write(handle, "DELETE FROM ext_files WHERE rid = ?1") { sqlite3_bind_int64($0, 1, rid) }
        }
    }

    func removeRoot(_ root: String) throws {
        let handle = try openIfNeeded()
        let rids = try queryRows(
            handle,
            "SELECT rid FROM ext_files WHERE root = ?1",
            bind: { bindText($0, 1, root) },
            row: { sqlite3_column_int64($0, 0) })
        for rid in rids {
            try deleteFTSRow(handle, rid: rid)
        }
        try write(handle, "DELETE FROM ext_files WHERE root = ?1") { bindText($0, 1, root) }
        try write(handle, "DELETE FROM ext_roots WHERE root = ?1") { bindText($0, 1, root) }
    }

    func pruneInactiveRoots(keeping activeRoots: Set<String>) throws {
        let handle = try openIfNeeded()
        let storedRoots = try queryRows(
            handle,
            "SELECT root FROM ext_roots UNION SELECT DISTINCT root FROM ext_files",
            bind: { _ in }, row: { textColumn($0, 0) })
        let stale = storedRoots.filter { !activeRoots.contains($0) }
        guard !stale.isEmpty else { return }
        try inTransaction {
            for root in stale {
                try removeRoot(root)
            }
        }
    }

    // MARK: - Private - SQLite

    private func openIfNeeded() throws -> OpaquePointer {
        if let existing = handleBox.pointer { return existing }
        let path: String
        if let databaseURL {
            let parent = databaseURL.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath: parent.path) {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            path = databaseURL.path
        } else {
            path = ":memory:"
        }
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(
            path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw IndexError.sqlite(code: code, message: message)
        }
        do {
            let pragmas =
                databaseURL == nil
                ? "PRAGMA busy_timeout=5000;"
                : """
                PRAGMA busy_timeout=5000;
                PRAGMA checkpoint_fullfsync=OFF;
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                """
            try exec(handle, pragmas)
            try exec(handle, Self.schema)
            isContentlessDeleteSupported = true
        } catch {
            sqlite3_close_v2(handle)
            throw error
        }
        handleBox.pointer = handle
        return handle
    }

    private func deleteFileRows(_ handle: OpaquePointer, matchingPath path: String) throws {
        let rids = try queryRows(
            handle,
            "SELECT rid FROM ext_files WHERE path = ?1",
            bind: { bindText($0, 1, path) },
            row: { sqlite3_column_int64($0, 0) })
        for rid in rids {
            try deleteFTSRow(handle, rid: rid)
            try write(handle, "DELETE FROM ext_files WHERE rid = ?1") { sqlite3_bind_int64($0, 1, rid) }
        }
    }

    private func deleteFTSRow(_ handle: OpaquePointer, rid: Int64) throws {
        guard isContentlessDeleteSupported else { return }
        try write(handle, "DELETE FROM ext_fts WHERE rowid = ?1") { sqlite3_bind_int64($0, 1, rid) }
    }

    private func exec(_ handle: OpaquePointer, _ sql: String) throws {
        try handleBox.exec(handle, sql) { IndexError.sqlite(code: $0, message: $1) }
    }

    private func write(_ handle: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void) throws {
        try handleBox.write(handle, sql, makeError: { IndexError.sqlite(code: $0, message: $1) }, bind: bind)
    }

    private func queryRows<T>(
        _ handle: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void, row: (OpaquePointer) -> T
    ) throws -> [T] {
        try handleBox.queryRows(
            handle, sql, makeError: { IndexError.sqlite(code: $0, message: $1) }, bind: bind, row: row)
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        SQLiteHandleBox.bindText(stmt, index, value)
    }

    private func textColumn(_ stmt: OpaquePointer, _ col: Int32) -> String {
        SQLiteHandleBox.textColumn(stmt, col)
    }

    private static func fileRecord(from stmt: OpaquePointer, startColumn col: Int32) -> FileRecord {
        FileRecord(
            id: SQLiteHandleBox.textColumn(stmt, col),
            root: SQLiteHandleBox.textColumn(stmt, col + 1),
            path: SQLiteHandleBox.textColumn(stmt, col + 2),
            folderLabel: SQLiteHandleBox.textColumn(stmt, col + 3),
            title: SQLiteHandleBox.textColumn(stmt, col + 4),
            excerpt: SQLiteHandleBox.textColumn(stmt, col + 5),
            stamp: MemoryFileStamp(
                device: sqlite3_column_int64(stmt, col + 6),
                inode: sqlite3_column_int64(stmt, col + 7),
                size: sqlite3_column_int64(stmt, col + 8),
                modifiedNanoseconds: sqlite3_column_int64(stmt, col + 9),
                changedNanoseconds: sqlite3_column_int64(stmt, col + 10)))
    }

    private static func escapeLike(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
