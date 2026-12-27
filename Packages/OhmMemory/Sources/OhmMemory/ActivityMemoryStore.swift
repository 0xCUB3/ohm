import Darwin
import Foundation
import SQLite3

// MARK: - Types

/// One text-only frontmost-window observation passed into `ActivityMemoryStore` (no screenshots or image buffers).
public struct ActivityObservation: Sendable, Equatable, Codable {
    public let timestamp: Date
    public let bundleID: String
    public let appName: String
    public let windowTitle: String
    public let url: String?
    public let summaryText: String
    public let contentHash: String?
    public init(
        timestamp: Date = Date(), bundleID: String, appName: String, windowTitle: String,
        url: String? = nil, summaryText: String = "", contentHash: String? = nil
    ) {
        self.timestamp = timestamp
        self.bundleID = bundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.url = url
        self.summaryText = summaryText
        self.contentHash = contentHash
    }
}

/// One persisted, secret-scrubbed activity timeline row.
public struct ActivityRecord: Sendable, Equatable, Hashable, Codable, Identifiable {
    public let id: Int64
    public let timestamp: Date
    public let lastSeenAt: Date
    public let bundleID: String
    public let appName: String
    public let windowTitle: String
    public let url: String?
    public let summaryText: String
    public let contentHash: String
    public let seenCount: Int
    public init(
        id: Int64, timestamp: Date, lastSeenAt: Date, bundleID: String, appName: String,
        windowTitle: String, url: String?, summaryText: String, contentHash: String, seenCount: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.lastSeenAt = lastSeenAt
        self.bundleID = bundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.url = url
        self.summaryText = summaryText
        self.contentHash = contentHash
        self.seenCount = seenCount
    }
}

/// Counts refer to stored timeline rows, including a repeated observation only once.
public struct ActivityOverview: Sendable, Equatable, Codable {
    // MARK: - Static Variables

    public static let empty = ActivityOverview(
        total: 0, emptyTextCount: 0, oldest: nil, newest: nil, appCount: 0, apps: [], recent: [])

    // MARK: - Types

    public struct App: Sendable, Equatable, Codable {
        public let appName: String
        public let count: Int
        public let emptyTextCount: Int
    }

    public struct Entry: Sendable, Equatable, Codable {
        public let lastSeenAt: Date
        public let appName: String
        public let windowTitle: String
        public let summaryText: String
    }

    // MARK: - Variables

    public let total: Int
    public let emptyTextCount: Int
    public let oldest: Date?
    public let newest: Date?
    public let appCount: Int
    public var apps: [App]
    public var recent: [Entry]

    // MARK: - Actions - Combined history

    public func merging(_ other: ActivityOverview) -> ActivityOverview {
        let groups = Dictionary(grouping: apps + other.apps, by: \.appName)
        let counts: [App] = groups.map { name, entries in
            App(
                appName: name, count: entries.reduce(0) { $0 + $1.count },
                emptyTextCount: entries.reduce(0) { $0 + $1.emptyTextCount })
        }
        let merged = counts.sorted { $0.count == $1.count ? $0.appName < $1.appName : $0.count > $1.count }
        return ActivityOverview(
            total: total + other.total, emptyTextCount: emptyTextCount + other.emptyTextCount,
            oldest: [oldest, other.oldest].compactMap { $0 }.min(),
            newest: [newest, other.newest].compactMap { $0 }.max(),
            appCount: groups.count, apps: Array(merged.prefix(32)),
            recent: Array((recent + other.recent).sorted { $0.lastSeenAt > $1.lastSeenAt }.prefix(6)))
    }
}

/// Summary metrics for the local activity timeline database.
public struct ActivityStoreStats: Sendable, Equatable, Codable {
    public static let empty = ActivityStoreStats(
        rowCount: 0, oldestTimestamp: nil, newestTimestamp: nil, databaseBytes: 0)
    public let rowCount: Int
    public let oldestTimestamp: Date?
    public let newestTimestamp: Date?
    public let databaseBytes: Int64
    public init(rowCount: Int, oldestTimestamp: Date?, newestTimestamp: Date?, databaseBytes: Int64) {
        self.rowCount = rowCount
        self.oldestTimestamp = oldestTimestamp
        self.newestTimestamp = newestTimestamp
        self.databaseBytes = databaseBytes
    }
}

/// Errors thrown by `ActivityMemoryStore`.
public enum ActivityMemoryStoreError: Error, Sendable, Equatable {
    case sqlite(code: Int32, message: String)
    case invalidDatabasePath(String)
}

// MARK: - ActivityMemoryStore

/// Ultra-low-RAM, text-only SQLite FTS5 store for Ohm's opt-in Context Awareness.
/// Stores `0600` observations in `activity.sqlite` with WAL mode, bounded retention (7 days / 5,000 rows),
/// consecutive deduplication, and mandatory secret scrubbing. Never opens SQLite for Private Space queries
/// and releases all handles on `relieveMemoryPressure()`.
public actor ActivityMemoryStore {
    // MARK: - Static Variables

    public static let defaultRetentionDays = 7
    public static let defaultMaxRows = 5_000
    public static let maxWindowTitleLength = 512
    public static let maxSummaryLength = 2_000
    public static let shared = ActivityMemoryStore()

    public static var defaultDatabaseURL: URL {
        MemoryVault.defaultRootDirectory.appendingPathComponent("activity.sqlite")
    }

    private static let dbSuffixes = ["", "-wal", "-shm"]
    private static let bm25Expr = "bm25(activity_fts, 2.5, 3.0, 1.5, 1.0)"
    private static let columnNames = [
        "id", "timestamp", "last_seen_at", "bundle_id", "app_name",
        "window_title", "url", "summary_text", "content_hash", "seen_count",
    ]
    private static let selectColumns = columnNames.joined(separator: ", ")
    private static let latestSQL =
        "SELECT \(selectColumns) FROM activity ORDER BY last_seen_at DESC, id DESC LIMIT 1"
    // Historical Ohm rows have no Space owner. Never include them in an agent's scoped results or counts.
    private static let otherApps =
        " AND (?5=0 OR (a.bundle_id NOT LIKE 'app.ohm.browser%' AND a.app_name != 'Ohm' COLLATE NOCASE))"
    private static let activityWindow =
        "FROM activity a WHERE last_seen_at >= ?1 AND last_seen_at < ?3 "
        + "AND (?2 = '' OR LOWER(app_name) = ?2 OR LOWER(bundle_id) = ?2)" + otherApps
    private static let recentSQL =
        "SELECT \(selectColumns) \(activityWindow) ORDER BY last_seen_at DESC, id DESC LIMIT ?4"
    private static let overviewSQL = """
        SELECT COALESCE(NULLIF(app_name, ''), bundle_id) AS app, COUNT(*) AS rows, SUM(summary_text = ''),
               SUM(COUNT(*)) OVER (), MIN(MIN(timestamp)) OVER (), MAX(MAX(last_seen_at)) OVER (),
               COUNT(*) OVER (), SUM(SUM(summary_text = '')) OVER ()
        \(activityWindow)
        GROUP BY app ORDER BY rows DESC, app LIMIT ?4
        """
    private static let searchSQL =
        "SELECT \(columnNames.map { "a.\($0)" }.joined(separator: ", ")), \(bm25Expr) "
        + "FROM activity_fts JOIN activity a ON a.id = activity_fts.rowid "
        + "WHERE activity_fts MATCH ?1 AND a.last_seen_at >= ?2 "
        + "AND (?3 = '' OR LOWER(a.app_name) = ?3 OR LOWER(a.bundle_id) = ?3)" + otherApps
        + " ORDER BY \(bm25Expr) ASC LIMIT ?4"
    private static let insertSQL =
        "INSERT INTO activity(timestamp, last_seen_at, bundle_id, app_name, window_title, url, summary_text, "
        + "content_hash, seen_count) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 1)"
    private static let updateSeenSQL = "UPDATE activity SET last_seen_at = ?1, seen_count = ?2 WHERE id = ?3"
    private static let deleteOlderSQL = "DELETE FROM activity WHERE last_seen_at < ?1"
    private static let deleteSinceSQL = "DELETE FROM activity WHERE last_seen_at >= ?1"
    private static let deleteOneSQL = "DELETE FROM activity WHERE id = ?1"
    private static let countSQL = "SELECT COUNT(*) FROM activity"
    private static let statsSQL = "SELECT COUNT(*), MIN(timestamp), MAX(last_seen_at) FROM activity"
    private static let pruneExcessSQL =
        "DELETE FROM activity WHERE id NOT IN (SELECT id FROM activity ORDER BY last_seen_at DESC, id DESC LIMIT ?1)"
    private static let schemaSQL = """
        PRAGMA busy_timeout=5000; PRAGMA checkpoint_fullfsync=OFF; PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-1024;
        PRAGMA wal_autocheckpoint=32; PRAGMA journal_size_limit=131072;
        BEGIN;
        CREATE TABLE IF NOT EXISTS activity(id INTEGER PRIMARY KEY AUTOINCREMENT, timestamp REAL NOT NULL, last_seen_at REAL NOT NULL, bundle_id TEXT NOT NULL, app_name TEXT NOT NULL, window_title TEXT NOT NULL, url TEXT, summary_text TEXT NOT NULL, content_hash TEXT NOT NULL, seen_count INTEGER NOT NULL DEFAULT 1);
        CREATE INDEX IF NOT EXISTS activity_last_seen ON activity(last_seen_at DESC, id DESC);
        CREATE INDEX IF NOT EXISTS activity_bundle ON activity(bundle_id, last_seen_at DESC);
        CREATE VIRTUAL TABLE IF NOT EXISTS activity_fts USING fts5(app_name, window_title, url, summary_text, content='activity', content_rowid='id', tokenize='porter unicode61 remove_diacritics 2');
        CREATE TRIGGER IF NOT EXISTS activity_ai AFTER INSERT ON activity BEGIN
            INSERT INTO activity_fts(rowid, app_name, window_title, url, summary_text) VALUES (new.id, new.app_name, new.window_title, COALESCE(new.url, ''), new.summary_text);
        END;
        CREATE TRIGGER IF NOT EXISTS activity_ad AFTER DELETE ON activity BEGIN
            INSERT INTO activity_fts(activity_fts, rowid, app_name, window_title, url, summary_text) VALUES ('delete', old.id, old.app_name, old.window_title, COALESCE(old.url, ''), old.summary_text);
        END;
        CREATE TRIGGER IF NOT EXISTS activity_au AFTER UPDATE OF app_name, window_title, url, summary_text ON activity BEGIN
            INSERT INTO activity_fts(activity_fts, rowid, app_name, window_title, url, summary_text) VALUES ('delete', old.id, old.app_name, old.window_title, COALESCE(old.url, ''), old.summary_text);
            INSERT INTO activity_fts(rowid, app_name, window_title, url, summary_text) VALUES (new.id, new.app_name, new.window_title, COALESCE(new.url, ''), new.summary_text);
        END;
        COMMIT;
        """

    // MARK: - Variables

    public let databaseURL: URL
    public let defaultRetentionDays: Int
    public let maxRows: Int
    private let spy: (any MemorySearchIndexSpy)?
    private let nowProvider: @Sendable () -> Date
    private let handleBox = SQLiteHandleBox()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Whether a SQLite handle is currently open.
    public var isOpen: Bool { handleBox.pointer != nil }

    // MARK: - Initializers

    public init(
        databaseURL: URL = ActivityMemoryStore.defaultDatabaseURL,
        retentionDays: Int = ActivityMemoryStore.defaultRetentionDays,
        maxRows: Int = ActivityMemoryStore.defaultMaxRows,
        spy: (any MemorySearchIndexSpy)? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.databaseURL = databaseURL.standardizedFileURL
        self.defaultRetentionDays = max(1, retentionDays)
        self.maxRows = max(1, maxRows)
        self.spy = spy
        self.nowProvider = nowProvider
    }

    // MARK: - Actions - Recording

    /// Scrubs secrets, enforces password-manager exclusions, deduplicates consecutive identical observations
    /// by extending `lastSeenAt`, and prunes expired or excess rows.
    @discardableResult
    public func record(_ observation: ActivityObservation, retentionDays: Int? = nil) throws -> ActivityRecord? {
        guard
            !ActivityWatcherExclusion.isExcluded(
                bundleID: observation.bundleID, appName: observation.appName, url: observation.url)
        else { return nil }

        let bundleID = Self.sanitize(observation.bundleID, limit: 256, multiline: false)
        let appName = Self.clean(observation.appName, limit: 256)
        guard !bundleID.isEmpty || !appName.isEmpty else { return nil }
        let windowTitle = Self.clean(observation.windowTitle, limit: Self.maxWindowTitleLength)
        let url = observation.url.flatMap { raw -> String? in
            let cleaned = Self.clean(MemoryVault.redactedSource(raw), limit: 1_024)
            return cleaned.isEmpty ? nil : cleaned
        }
        let summaryText = Self.clean(observation.summaryText, limit: Self.maxSummaryLength, multiline: true)
        let contentHash =
            if let provided = observation.contentHash?.trimmingCharacters(in: .whitespacesAndNewlines),
                !provided.isEmpty
            {
                String(provided.prefix(128))
            } else {
                MemoryVault.sha256Hex(Data("\(bundleID)\n\(windowTitle)\n\(url ?? "")\n\(summaryText)".utf8))
            }

        let handle = try openIfNeeded()
        spy?.recordIndexOperation("activity:record")
        let observedSeconds = observation.timestamp.timeIntervalSince1970
        let retention = Double(max(1, retentionDays ?? defaultRetentionDays)) * 86_400
        let cutoffSeconds = nowProvider().timeIntervalSince1970 - retention
        var recorded: ActivityRecord?
        try inImmediateTransaction(handle) {
            let latest = try queryRows(handle, Self.latestSQL, bind: { _ in }, row: readRecord).first
            if let latest, latest.bundleID == bundleID, latest.windowTitle == windowTitle,
                latest.contentHash == contentHash
            {
                let extended = max(latest.lastSeenAt.timeIntervalSince1970, observedSeconds)
                let nextCount = latest.seenCount + 1
                try write(handle, Self.updateSeenSQL) {
                    sqlite3_bind_double($0, 1, extended)
                    sqlite3_bind_int64($0, 2, Int64(nextCount))
                    sqlite3_bind_int64($0, 3, latest.id)
                }
                recorded = ActivityRecord(
                    id: latest.id, timestamp: latest.timestamp, lastSeenAt: Date(timeIntervalSince1970: extended),
                    bundleID: latest.bundleID, appName: latest.appName, windowTitle: latest.windowTitle,
                    url: latest.url, summaryText: latest.summaryText, contentHash: latest.contentHash,
                    seenCount: nextCount)
            } else {
                try write(handle, Self.insertSQL) {
                    sqlite3_bind_double($0, 1, observedSeconds)
                    sqlite3_bind_double($0, 2, observedSeconds)
                    bindText($0, 3, bundleID)
                    bindText($0, 4, appName)
                    bindText($0, 5, windowTitle)
                    if let url { bindText($0, 6, url) } else { sqlite3_bind_null($0, 6) }
                    bindText($0, 7, summaryText)
                    bindText($0, 8, contentHash)
                }
                recorded = ActivityRecord(
                    id: sqlite3_last_insert_rowid(handle), timestamp: observation.timestamp,
                    lastSeenAt: observation.timestamp, bundleID: bundleID, appName: appName,
                    windowTitle: windowTitle, url: url, summaryText: summaryText, contentHash: contentHash,
                    seenCount: 1)
            }
            try pruneLocked(handle, cutoffSeconds: cutoffSeconds)
        }
        enforcePermissions()
        return recorded
    }

    // MARK: - Actions - Querying

    /// Returns the most recent activity rows visible to `context`, those last seen before `before` when given. Zero SQLite opens in a Private Space.
    public func recent(
        limit: Int = 20, since: Date? = nil, before: Date? = nil, app: String? = nil, otherAppsOnly: Bool = false,
        context: MemoryAccessContext
    ) throws -> [ActivityRecord] {
        var gate = ActivityWatcherGate()
        guard gate.evaluateQuery(isPrivateSpace: context.isPrivateSpace), limit > 0, databaseFileExists() else {
            return []
        }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("activity:recent")
        return try queryRows(
            handle, Self.recentSQL,
            bind: {
                bindWindow($0, since: since, before: before, app: app)
                sqlite3_bind_int($0, 4, Int32(min(limit, 500)))
                sqlite3_bind_int($0, 5, otherAppsOnly ? 1 : 0)
            },
            row: readRecord)
    }

    /// Counts the entire matching window while returning only the busiest apps and a few recent snippets.
    public func overview(
        since: Date? = nil, before: Date? = nil, app: String? = nil, otherAppsOnly: Bool = false,
        context: MemoryAccessContext
    ) throws -> ActivityOverview {
        var gate = ActivityWatcherGate()
        guard gate.evaluateQuery(isPrivateSpace: context.isPrivateSpace), databaseFileExists() else { return .empty }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("activity:overview")
        let groups = try queryRows(
            handle, Self.overviewSQL,
            bind: {
                bindWindow($0, since: since, before: before, app: app)
                sqlite3_bind_int($0, 4, otherAppsOnly ? -1 : 32)
                sqlite3_bind_int($0, 5, otherAppsOnly ? 1 : 0)
            },
            row: { statement in
                let app = ActivityOverview.App(
                    appName: textColumn(statement, 0), count: Int(sqlite3_column_int64(statement, 1)),
                    emptyTextCount: Int(sqlite3_column_int64(statement, 2)))
                return (
                    app: app, total: Int(sqlite3_column_int64(statement, 3)), oldest: optionalDateColumn(statement, 4),
                    newest: optionalDateColumn(statement, 5), appCount: Int(sqlite3_column_int64(statement, 6)),
                    emptyTextCount: Int(sqlite3_column_int64(statement, 7))
                )
            })
        guard let counts = groups.first else { return .empty }
        let entries = try recent(
            limit: 6, since: since, before: before, app: app, otherAppsOnly: otherAppsOnly, context: context
        ).map {
            ActivityOverview.Entry(
                lastSeenAt: $0.lastSeenAt, appName: $0.appName.isEmpty ? $0.bundleID : $0.appName,
                windowTitle: String($0.windowTitle.prefix(100)), summaryText: String($0.summaryText.prefix(200)))
        }
        return ActivityOverview(
            total: counts.total, emptyTextCount: counts.emptyTextCount, oldest: counts.oldest, newest: counts.newest,
            appCount: counts.appCount,
            apps: groups.map(\.app), recent: entries)
    }

    /// Full-text FTS5 search combining BM25 relevance with recency decay. Zero SQLite opens in a Private Space.
    public func search(
        query: String, limit: Int = 20, since: Date? = nil, app: String? = nil, otherAppsOnly: Bool = false,
        context: MemoryAccessContext
    ) throws -> [ActivityRecord] {
        var gate = ActivityWatcherGate()
        guard gate.evaluateQuery(isPrivateSpace: context.isPrivateSpace), limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return try recent(limit: limit, since: since, app: app, otherAppsOnly: otherAppsOnly, context: context)
        }
        guard databaseFileExists() else { return [] }
        let expressions = MemorySearchIndex.matchExpressions(
            for: trimmed, columns: "{app_name window_title url summary_text}")
        guard !expressions.isEmpty else { return [] }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("activity:search")
        let clampedLimit = max(1, min(limit, 200))
        let candidateLimit = Int32(min(500, max(clampedLimit * 3, 40)))
        let (sinceSeconds, appFilter) = Self.queryWindow(since: since, app: app)
        let nowSeconds = nowProvider().timeIntervalSince1970
        var bestByID: [Int64: (record: ActivityRecord, score: Double)] = [:]
        bestByID.reserveCapacity(clampedLimit)
        for (tierIndex, expression) in expressions.enumerated() {
            let tierBonus = max(0.0, 2.0 - Double(tierIndex) * 0.5)
            let rows = try queryRows(
                handle, Self.searchSQL,
                bind: {
                    bindText($0, 1, expression)
                    sqlite3_bind_double($0, 2, sinceSeconds)
                    bindText($0, 3, appFilter)
                    sqlite3_bind_int($0, 4, candidateLimit)
                    sqlite3_bind_int($0, 5, otherAppsOnly ? 1 : 0)
                },
                row: { (self.readRecord($0), sqlite3_column_double($0, 10)) })
            for (record, bm25Rank) in rows {
                let ageHours = max(0.0, (nowSeconds - record.lastSeenAt.timeIntervalSince1970) / 3_600.0)
                let composite = min(25.0, max(0.0, -bm25Rank)) + 2.0 * exp(-ageHours / 72.0) + tierBonus
                if let existing = bestByID[record.id], existing.score >= composite { continue }
                bestByID[record.id] = (record, composite)
            }
            if bestByID.count >= clampedLimit { break }
        }
        return bestByID.values.sorted {
            ($0.score, $0.record.lastSeenAt, $0.record.id) > ($1.score, $1.record.lastSeenAt, $1.record.id)
        }.prefix(clampedLimit).map(\.record)
    }

    /// Removes rows older than `cutoff`, or clears everything when `cutoff == nil`.
    @discardableResult
    public func clear(olderThan cutoff: Date? = nil) throws -> Int {
        try deleteMatching(Self.deleteOlderSQL, cutoff: cutoff, checkpoint: cutoff == nil)
    }
    /// Removes rows seen at or after `cutoff` with one parameterized statement and WAL checkpoint.
    @discardableResult
    public func clear(since cutoff: Date) throws -> Int {
        try deleteMatching(Self.deleteSinceSQL, cutoff: cutoff, checkpoint: true)
    }
    /// Removes one row and its search entry, compacting FTS5/WAL residue on disk.
    @discardableResult
    public func delete(id: Int64) throws -> Bool {
        guard databaseFileExists() else { return false }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("activity:clear")
        try write(handle, Self.deleteOneSQL) { sqlite3_bind_int64($0, 1, id) }
        let removed = sqlite3_changes(handle) > 0
        if removed {
            try? exec(handle, "INSERT INTO activity_fts(activity_fts) VALUES('optimize');")
            try? exec(handle, "VACUUM;")
            try? exec(handle, "PRAGMA wal_checkpoint(TRUNCATE);")
        }
        return removed
    }
    private func deleteMatching(_ sql: String, cutoff: Date?, checkpoint: Bool) throws -> Int {
        guard databaseFileExists() else { return 0 }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("activity:clear")
        var deleted = 0
        try inImmediateTransaction(handle) {
            if let cutoff {
                try write(handle, sql) { sqlite3_bind_double($0, 1, cutoff.timeIntervalSince1970) }
            } else {
                try exec(handle, "DELETE FROM activity;")
            }
            deleted = Int(sqlite3_changes(handle))
        }
        if cutoff == nil {
            try? exec(handle, "INSERT INTO activity_fts(activity_fts) VALUES('delete-all');")
            try? exec(handle, "VACUUM;")
            try? exec(handle, "PRAGMA wal_checkpoint(TRUNCATE);")
        } else if deleted > 0 {
            try? exec(handle, "INSERT INTO activity_fts(activity_fts) VALUES('optimize');")
            try? exec(handle, "VACUUM;")
            try? exec(handle, "PRAGMA wal_checkpoint(TRUNCATE);")
        } else if checkpoint {
            try? exec(handle, "PRAGMA wal_checkpoint(TRUNCATE);")
        }
        return deleted
    }
    /// Returns row count, time bounds, and on-disk size without creating a database if none exists.
    public func stats() throws -> ActivityStoreStats {
        guard databaseFileExists() else { return .empty }
        let handle = try openIfNeeded()
        spy?.recordIndexOperation("activity:stats")
        let summary =
            try queryRows(
                handle, Self.statsSQL, bind: { _ in },
                row: { (Int(sqlite3_column_int64($0, 0)), optionalDateColumn($0, 1), optionalDateColumn($0, 2)) }
            ).first ?? (0, nil, nil)
        let totalBytes = Self.dbSuffixes.reduce(Int64(0)) { total, suffix in
            var st = stat()
            return lstat(databaseURL.path + suffix, &st) == 0 ? total + Int64(st.st_size) : total
        }
        return ActivityStoreStats(
            rowCount: summary.0, oldestTimestamp: summary.1, newestTimestamp: summary.2, databaseBytes: totalBytes)
    }

    // MARK: - Actions - Memory Pressure

    /// Finalizes all prepared statements and closes SQLite so resident memory returns to zero.
    public func relieveMemoryPressure() {
        if handleBox.close() { spy?.recordIndexOperation("activity:close") }
    }

    // MARK: - Actions - SQLite

    private func pruneLocked(_ handle: OpaquePointer, cutoffSeconds: Double) throws {
        try write(handle, Self.deleteOlderSQL) { sqlite3_bind_double($0, 1, cutoffSeconds) }
        let count =
            try queryRows(handle, Self.countSQL, bind: { _ in }, row: { Int(sqlite3_column_int64($0, 0)) }).first ?? 0
        if count > maxRows { try write(handle, Self.pruneExcessSQL) { sqlite3_bind_int64($0, 1, Int64(maxRows)) } }
    }
    private func databaseFileExists() -> Bool { fileMode(databaseURL.path) == S_IFREG }
    private func fileMode(_ path: String) -> mode_t? {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_mode & S_IFMT : nil
    }

    private func openIfNeeded() throws -> OpaquePointer {
        if let existing = handleBox.pointer { return existing }
        if databaseURL.path.contains("\0") || fileMode(databaseURL.path) == S_IFLNK {
            throw ActivityMemoryStoreError.invalidDatabasePath(databaseURL.path)
        }
        let parent = databaseURL.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            _ = chmod(parent.path, S_IRWXU)
        }
        if fileMode(parent.path) == S_IFLNK {
            throw ActivityMemoryStoreError.invalidDatabasePath(parent.path)
        }
        spy?.recordIndexOperation("activity:open")
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(
            databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw ActivityMemoryStoreError.sqlite(code: code, message: message)
        }
        do { try exec(handle, Self.schemaSQL) } catch {
            sqlite3_close_v2(handle)
            throw error
        }
        handleBox.pointer = handle
        enforcePermissions()
        return handle
    }
    private func enforcePermissions() {
        for suffix in Self.dbSuffixes where fileMode(databaseURL.path + suffix) == S_IFREG {
            _ = chmod(databaseURL.path + suffix, S_IRUSR | S_IWUSR)
        }
    }
    private func inImmediateTransaction(_ handle: OpaquePointer, _ body: () throws -> Void) throws {
        try exec(handle, "BEGIN IMMEDIATE;")
        do {
            try body()
            try exec(handle, "COMMIT;")
        } catch {
            try? exec(handle, "ROLLBACK;")
            throw error
        }
    }
    private func exec(_ handle: OpaquePointer, _ sql: String) throws {
        var errmsg: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, sql, nil, nil, &errmsg)
        guard code != SQLITE_OK else { return }
        let message = errmsg.map { String(cString: $0) } ?? "exec error"
        sqlite3_free(errmsg)
        throw ActivityMemoryStoreError.sqlite(code: code, message: message)
    }
    private func withStatement<T>(
        _ handle: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void, body: (OpaquePointer) throws -> T
    ) throws -> T {
        let stmt: OpaquePointer
        if let cached = handleBox.statementCache[sql] {
            stmt = cached
        } else {
            var prepared: OpaquePointer?
            let code = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &prepared, nil)
            guard code == SQLITE_OK, let prepared else { throw stepError(handle, code) }
            handleBox.statementCache[sql] = prepared
            stmt = prepared
        }
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bind(stmt)
        return try body(stmt)
    }
    private func stepError(_ handle: OpaquePointer, _ code: Int32) -> ActivityMemoryStoreError {
        .sqlite(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }
    private func write(_ handle: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void) throws {
        try withStatement(handle, sql, bind: bind) { stmt in
            let code = sqlite3_step(stmt)
            guard code == SQLITE_DONE else { throw stepError(handle, code) }
        }
    }
    private func queryRows<T>(
        _ handle: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void, row: (OpaquePointer) -> T
    ) throws -> [T] {
        try withStatement(handle, sql, bind: bind) { stmt in
            var results: [T] = []
            while true {
                let code = sqlite3_step(stmt)
                if code == SQLITE_ROW {
                    results.append(row(stmt))
                } else if code == SQLITE_DONE {
                    return results
                } else {
                    throw stepError(handle, code)
                }
            }
        }
    }

    private func readRecord(_ stmt: OpaquePointer) -> ActivityRecord {
        ActivityRecord(
            id: sqlite3_column_int64(stmt, 0),
            timestamp: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
            lastSeenAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
            bundleID: textColumn(stmt, 3), appName: textColumn(stmt, 4), windowTitle: textColumn(stmt, 5),
            url: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : textColumn(stmt, 6),
            summaryText: textColumn(stmt, 7), contentHash: textColumn(stmt, 8),
            seenCount: Int(sqlite3_column_int64(stmt, 9)))
    }

    private func optionalDateColumn(_ stmt: OpaquePointer, _ col: Int32) -> Date? {
        sqlite3_column_type(stmt, col) == SQLITE_NULL
            ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, col))
    }

    private func bindWindow(_ statement: OpaquePointer, since: Date?, before: Date?, app: String?) {
        let (sinceSeconds, appFilter) = Self.queryWindow(since: since, app: app)
        sqlite3_bind_double(statement, 1, sinceSeconds)
        bindText(statement, 2, appFilter)
        sqlite3_bind_double(statement, 3, before?.timeIntervalSince1970 ?? .greatestFiniteMagnitude)
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        _ = value.withCString { sqlite3_bind_text(stmt, index, $0, -1, transient) }
    }
    private func textColumn(_ stmt: OpaquePointer, _ col: Int32) -> String {
        sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? ""
    }

    // MARK: - Actions - Sanitization

    private static func queryWindow(since: Date?, app: String?) -> (Double, String) {
        (
            since?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude,
            app?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        )
    }

    private static func clean(_ raw: String, limit: Int, multiline: Bool = false) -> String {
        sanitize(MemoryRiskScanner.scrubSecrets(raw).scrubbed, limit: limit, multiline: multiline)
    }

    private static func sanitize(_ raw: String, limit: Int, multiline: Bool) -> String {
        guard limit > 0 else { return "" }
        var out = ""
        out.reserveCapacity(min(raw.utf8.count, limit))
        var count = 0
        var pendingSpace = false
        var pendingNewline = false
        for ch in raw {
            if multiline && (ch == "\n" || ch == "\r\n") {
                pendingNewline = count > 0
                pendingSpace = false
            } else if ch.isWhitespace {
                pendingSpace = count > 0 && !pendingNewline
            } else {
                if pendingNewline || pendingSpace {
                    guard count < limit else { break }
                    out.append(pendingNewline ? "\n" : " ")
                    count += 1
                    pendingNewline = false
                    pendingSpace = false
                }
                guard count < limit else { break }
                out.append(ch)
                count += 1
            }
        }
        return out
    }
}
