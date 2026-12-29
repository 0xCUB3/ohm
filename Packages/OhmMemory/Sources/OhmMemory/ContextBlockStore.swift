import Darwin
import Foundation
import SQLite3

// MARK: - Types

public enum ContextCaptureKind: String, Codable, CaseIterable, Sendable {
    case webPage = "web_page"
    case draftInput = "draft_input"
    case selection
    case nativeApp = "native_app"
    case clipboard
    case notification
    case meetingAudio = "meeting_audio"
}

public enum ContextCoverage: String, Codable, Sendable {
    case full, partial, visible
}

public enum ContextCaptureTrigger: String, Codable, Sendable {
    case loadSettled, navigation, scroll, typingIdle, formSubmit, tabBlur, selection, appSwitch, windowChange
    case clipboard, notification, meetingChunk, manual
}

/// A snapshot after the adapter has checked screen state, secure input, and permission to read the source.
/// Ohm pages and fields must carry their owning Space. Native observations may be Mac-wide.
public struct ContextCapture: Sendable {
    public let capturedAt: Date
    public let spaceID: UUID?
    public let kind: ContextCaptureKind
    public let bundleID: String
    public let appName: String
    public let canonicalURL: String?
    public let documentPath: String?
    public let title: String
    public let text: String
    public let trigger: ContextCaptureTrigger
    public let coverage: ContextCoverage
    public let isPrivateSpace: Bool
    public let isLockedSpace: Bool
    /// An optional stable discriminator for separate fields or conversations on the same page.
    public let sourceKey: String?

    public init(
        capturedAt: Date = Date(), spaceID: UUID? = nil, kind: ContextCaptureKind, bundleID: String, appName: String,
        canonicalURL: String? = nil, documentPath: String? = nil, title: String, text: String,
        trigger: ContextCaptureTrigger = .manual, coverage: ContextCoverage = .full,
        isPrivateSpace: Bool = false, isLockedSpace: Bool = false, sourceKey: String? = nil
    ) {
        self.capturedAt = capturedAt
        self.spaceID = spaceID
        self.kind = kind
        self.bundleID = bundleID
        self.appName = appName
        self.canonicalURL = canonicalURL
        self.documentPath = documentPath
        self.title = title
        self.text = text
        self.trigger = trigger
        self.coverage = coverage
        self.isPrivateSpace = isPrivateSpace
        self.isLockedSpace = isLockedSpace
        self.sourceKey = sourceKey
    }
}

public struct ContextRevisionSummary: Sendable, Codable, Identifiable, Equatable {
    public let id: Int64
    public let sourceID: Int64
    public let spaceID: UUID?
    public let kind: ContextCaptureKind
    public let bundleID: String
    public let appName: String
    public let canonicalURL: String?
    public let documentPath: String?
    public let title: String
    public let capturedAt: Date
    public let lastSeenAt: Date
    public let seenCount: Int
    public let dwellSeconds: Double
    public let trigger: ContextCaptureTrigger
    public let coverage: ContextCoverage
    public let previewText: String
    public let totalChars: Int
}

public typealias ContextRevision = ContextRevisionSummary
public typealias ContextOverview = ActivityOverview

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
}

/// Errors thrown by `ContextBlockStore`.
public enum ActivityMemoryStoreError: Error, Sendable, Equatable {
    case sqlite(code: Int32, message: String)
    case invalidDatabasePath(String)
}

public struct ContextSearchHit: Sendable, Codable, Equatable {
    public let revision: ContextRevisionSummary
    public let snippet: String
    public let score: Double
}

public struct ContextRevisionText: Sendable, Codable, Equatable {
    public let revisionId: Int64
    public let text: String
    public let offset: Int
    public let nextOffset: Int?
    public let totalChars: Int
    public let hasMore: Bool
}

public struct ContextStoreStats: Sendable, Equatable, Codable {
    public let revisionCount: Int
    public let blockCount: Int
    public let databaseBytes: Int64
    public let compressedBytes: Int64
    public let uncompressedChars: Int
    public let oldestTimestamp: Date?
    public let newestTimestamp: Date?
}

/// The active Space comes from the caller's access context. A filter may only narrow it.
struct ContextAccess: Sendable {
    // gdp: law Protected Spaces never open the store: (privateSpace || locked) implies !result
    // gdp: law A filter cannot grant another Space: !matches implies !result
    // gdp: law Ordinary matching access works: (!privateSpace && !locked && matches) implies result
    func permits(privateSpace: Bool, locked: Bool, matches: Bool) -> Bool {
        return !privateSpace && !locked && matches
    }

    // gdp: law Captures require opt in: result implies (enabled && sourceEnabled)
    // gdp: law Paused or excluded content stays out: (paused || excluded) implies !result
    // gdp: law Browser content requires a Space: (browser && !scoped) implies !result
    func captures(enabled: Bool, sourceEnabled: Bool, paused: Bool, excluded: Bool, browser: Bool, scoped: Bool) -> Bool
    {
        return enabled && sourceEnabled && !paused && !excluded && (!browser || scoped)
    }

    // gdp: law Only recent edits of the same document coalesce: result implies (recent && editable && related)
    // gdp: law Truncation preserves the previous draft: !retained implies !result
    func coalesces(recent: Bool, editable: Bool, retained: Bool, related: Bool) -> Bool {
        return recent && editable && retained && related
    }

    // gdp: law Forgotten content stays forgotten: (source || snapshot) implies !result
    // gdp: law New snapshots remain eligible: (!source && !snapshot) implies result
    func accepts(source: Bool, snapshot: Bool) -> Bool {
        return !source && !snapshot
    }
}

// MARK: - ContextBlockStore

/// The index contains postings only. Text lives once per Space in compressed blocks, and reads inflate
/// only blocks intersecting the requested character range. All changes to a snapshot share a transaction.
public actor ContextBlockStore {
    // MARK: - Static Variables

    public static let targetBlockChars = 4_000
    public static let defaultMaxRevisions = 50_000
    public static let defaultMaxCompressedBytes = 250 * 1024 * 1024
    public static let shared = ContextBlockStore()
    public static var defaultDatabaseURL: URL {
        MemoryVault.defaultRootDirectory.appendingPathComponent("context-blocks.sqlite")
    }

    private static let macWide = "mac-wide"
    private static let metadataColumns = """
        r.id,r.source_id,s.space_key,s.kind,s.bundle_id,s.app_name,s.canonical_url,s.document_path,s.title,
        r.captured_at,r.last_seen_at,r.seen_count,r.dwell_seconds,r.trigger,r.coverage
        """
    private static let columns = metadataColumns + ",r.preview_text,r.total_chars"
    private static let joined = "context_revision r JOIN context_source s ON s.id=r.source_id"
    private static let searchSchema = """
        CREATE VIRTUAL TABLE IF NOT EXISTS context_fts USING fts5(
            title,app_name,canonical_url,preview_text,body,content='',contentless_delete=1,
            tokenize='porter unicode61 remove_diacritics 2');
        """
    private static let schema = """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        PRAGMA foreign_keys=ON;
        PRAGMA secure_delete=ON;
        PRAGMA temp_store=MEMORY;
        PRAGMA cache_size=-1024;
        PRAGMA journal_size_limit=131072;
        BEGIN IMMEDIATE;
        CREATE TABLE IF NOT EXISTS context_source(
            id INTEGER PRIMARY KEY AUTOINCREMENT, space_key TEXT NOT NULL, kind TEXT NOT NULL,
            bundle_id TEXT NOT NULL, app_name TEXT NOT NULL, canonical_url TEXT, document_path TEXT,
            title TEXT NOT NULL, source_key TEXT NOT NULL UNIQUE);
        CREATE TABLE IF NOT EXISTS context_revision(
            id INTEGER PRIMARY KEY AUTOINCREMENT, source_id INTEGER NOT NULL REFERENCES context_source(id),
            captured_at REAL NOT NULL, last_seen_at REAL NOT NULL, seen_count INTEGER NOT NULL DEFAULT 1,
            dwell_seconds REAL NOT NULL DEFAULT 0, trigger TEXT NOT NULL, coverage TEXT NOT NULL,
            block_hashes_json TEXT NOT NULL, preview_text TEXT NOT NULL, total_chars INTEGER NOT NULL);
        CREATE INDEX IF NOT EXISTS context_latest ON context_revision(source_id,last_seen_at DESC,id DESC);
        CREATE INDEX IF NOT EXISTS context_seen ON context_revision(last_seen_at DESC,id DESC);
        CREATE TABLE IF NOT EXISTS context_block(
            space_hash TEXT PRIMARY KEY, space_key TEXT NOT NULL, zbody BLOB NOT NULL, raw_len INTEGER NOT NULL);
        -- Keep the byte budget in the same transaction as each unique block. A dwell update must
        -- never scan the entire block table, especially when many revisions share a document.
        CREATE TABLE IF NOT EXISTS context_usage(id INTEGER PRIMARY KEY CHECK(id=1),bytes INTEGER NOT NULL);
        INSERT OR IGNORE INTO context_usage VALUES(1,0);
        CREATE TABLE IF NOT EXISTS context_meta(id INTEGER PRIMARY KEY CHECK(id=1),generation INTEGER NOT NULL);
        INSERT OR IGNORE INTO context_meta VALUES(1,1);
        CREATE TRIGGER IF NOT EXISTS context_charge AFTER INSERT ON context_block BEGIN
            UPDATE context_usage SET bytes=bytes+length(new.zbody);
        END;
        CREATE TRIGGER IF NOT EXISTS context_refund AFTER DELETE ON context_block BEGIN
            UPDATE context_usage SET bytes=bytes-length(old.zbody);
        END;
        CREATE TABLE IF NOT EXISTS context_block_ref(
            revision_id INTEGER NOT NULL REFERENCES context_revision(id) ON DELETE CASCADE,
            ordinal INTEGER NOT NULL, space_hash TEXT NOT NULL REFERENCES context_block(space_hash),
            char_start INTEGER NOT NULL, PRIMARY KEY(revision_id,ordinal)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS context_refs ON context_block_ref(space_hash);
        CREATE INDEX IF NOT EXISTS context_offsets ON context_block_ref(revision_id,char_start);
        \(searchSchema)
        CREATE TABLE IF NOT EXISTS context_tombstone(source_key_hash TEXT PRIMARY KEY, forgotten_at REAL NOT NULL);
        CREATE TRIGGER IF NOT EXISTS context_remove_ref AFTER DELETE ON context_block_ref BEGIN
            DELETE FROM context_block WHERE space_hash=old.space_hash
                AND NOT EXISTS(SELECT 1 FROM context_block_ref WHERE space_hash=old.space_hash);
        END;
        CREATE TRIGGER IF NOT EXISTS context_remove_revision AFTER DELETE ON context_revision BEGIN
            DELETE FROM context_fts WHERE rowid=old.id;
            DELETE FROM context_source WHERE id=old.source_id
                AND NOT EXISTS(SELECT 1 FROM context_revision WHERE source_id=old.source_id);
        END;
        COMMIT;
        """

    // MARK: - Types

    private struct Block {
        let hash: String
        let text: String
    }

    private enum Value {
        case text(String?)
        case number(Int64)
        case real(Double)
        case blob(Data)
    }

    private enum Failure: Error {
        case corruptData
    }

    private struct DigestCacheKey: Hashable {
        let scopeKey: String
        let sinceBucket: Int64
        let usesDayBucket: Bool
        let maxTokens: Int
        let retentionDays: Int
        let preferencesFingerprint: String
    }

    private struct CachedDigest {
        let generation: UInt64
        let digest: ContextActivityDigest
    }

    // MARK: - Variables

    public nonisolated let databaseURL: URL
    public var isOpen: Bool { handle.pointer != nil }
    public nonisolated var isEnabled: Bool { preferences().isEnabled }
    private var exists: Bool { isOpen || FileManager.default.fileExists(atPath: databaseURL.path) }
    private let handle = SQLiteHandleBox()
    private let access = ContextAccess()
    private let maxRevisions: Int
    private let maxCompressedBytes: Int64
    private let spy: (any MemorySearchIndexSpy)?
    private let now: @Sendable () -> Date
    private var activityVault: MemoryVault?
    private let preferences: @Sendable () -> ActivityWatcherPreferences
    private var dbGeneration: UInt64?
    private var preferencesGeneration: UInt64 = 0
    private var lastPreferencesFingerprint: String?
    private var transactionBumpedGeneration = false
    private var digestCache: [DigestCacheKey: CachedDigest] = [:]

    // MARK: - Initializers

    public init(
        databaseURL: URL = ContextBlockStore.defaultDatabaseURL,
        maxRevisions: Int = ContextBlockStore.defaultMaxRevisions,
        maxCompressedBytes: Int = ContextBlockStore.defaultMaxCompressedBytes,
        spy: (any MemorySearchIndexSpy)? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        preferencesProvider: @escaping @Sendable () -> ActivityWatcherPreferences = { .load() }
    ) {
        self.databaseURL = databaseURL.standardizedFileURL
        self.maxRevisions = max(1, maxRevisions)
        self.maxCompressedBytes = Int64(max(1, maxCompressedBytes))
        self.spy = spy
        self.now = nowProvider
        self.preferences = preferencesProvider
    }

    // MARK: - Actions - Recording

    @discardableResult
    public func record(_ capture: ContextCapture, retentionDays: Int? = nil) throws -> ContextRevision? {
        guard access.permits(privateSpace: capture.isPrivateSpace, locked: capture.isLockedSpace, matches: true),
            !capture.text.isEmpty
        else { return nil }
        let settings = preferences()
        let bundle = Self.scrub(capture.bundleID).trimmingCharacters(in: .whitespacesAndNewlines)
        let app = Self.scrub(capture.appName).trimmingCharacters(in: .whitespacesAndNewlines)
        let browser =
            capture.kind == .webPage || bundle.lowercased().hasPrefix("app.ohm.browser")
            || app.lowercased() == "ohm"
        let excluded = ActivityWatcherExclusion.isExcluded(
            bundleID: bundle, appName: app, url: capture.canonicalURL,
            userExcludedBundleIDs: settings.excludedApps, userExcludedDomains: settings.excludedDomains)
        let sourceEnabled = settings.allows(capture.kind, inBrowser: browser)
        guard !bundle.isEmpty || !app.isEmpty,
            access.captures(
                enabled: settings.isEnabled, sourceEnabled: sourceEnabled, paused: settings.pauseEnd(at: now()) != nil,
                excluded: excluded, browser: browser, scoped: capture.spaceID != nil)
        else { return nil }

        let space = capture.spaceID?.uuidString ?? Self.macWide
        let url = capture.canonicalURL.map { Self.scrub(MemoryVault.redactedSource($0)) }
        let path = capture.documentPath.map(Self.scrub)
        let title = Self.scrub(capture.title)
        let identity = [
            space, capture.kind.rawValue, bundle.isEmpty ? app : bundle, url ?? path ?? title,
            capture.sourceKey.map(Self.scrub),
        ]
        let sourceKey = MemoryVault.sha256Hex(try JSONEncoder().encode(identity))
        let cutoff = cutoff(days: retentionDays ?? settings.retentionPeriod.days)
        let timestamp = capture.capturedAt.timeIntervalSince1970
        guard timestamp >= cutoff else { return nil }

        // Scan before splitting too, so a credential straddling two blocks cannot survive as two fragments.
        let blocks = Self.blocks(Self.scrub(capture.text), space: space)
        guard !blocks.isEmpty else { return nil }
        return try transaction {
            try execute("DELETE FROM context_revision WHERE last_seen_at < ?", [.real(cutoff)])
            if sqlite3_changes(try open()) > 0 { try markMutated() }
            let previous = try rows(
                """
                SELECT r.id,r.block_hashes_json,r.total_chars,r.coverage,r.last_seen_at FROM \(Self.joined)
                WHERE s.source_key=? ORDER BY r.last_seen_at DESC,r.id DESC LIMIT 1
                """, [.text(sourceKey)]
            ) { row in
                (
                    id: sqlite3_column_int64(row, 0), json: string(row, 1), chars: Int(sqlite3_column_int64(row, 2)),
                    coverage: string(row, 3), lastSeen: sqlite3_column_double(row, 4)
                )
            }.first
            let append = previous != nil && capture.coverage == .partial
            var hashes: [String] = []
            var additions = blocks
            if append, let previous {
                hashes = try JSONDecoder().decode([String].self, from: Data(previous.json.utf8))
                var seen = Set(hashes)
                additions = blocks.filter { seen.insert($0.hash).inserted }
            }
            var first = hashes.count
            hashes.append(contentsOf: additions.map(\.hash))
            let json = String(decoding: try JSONEncoder().encode(hashes), as: UTF8.self)
            let snapshot = Self.snapshotKey(sourceKey, json)
            guard access.accepts(source: try forgotten(sourceKey), snapshot: try forgotten(snapshot)) else {
                return nil
            }
            // A scrolling page must not append a previously forgotten standalone snapshot to a newer one.
            if append && !additions.isEmpty {
                let incoming = String(decoding: try JSONEncoder().encode(blocks.map(\.hash)), as: UTF8.self)
                if try forgotten(Self.snapshotKey(sourceKey, incoming)) { return nil }
            }

            let id: Int64
            var same = previous?.json == json
            var replace = false
            if let previous, !same, !append, previous.coverage == capture.coverage.rawValue,
                [.draftInput, .webPage, .nativeApp].contains(capture.kind)
            {
                let recent = (0...300).contains(timestamp - previous.lastSeen)
                if recent || capture.kind == .nativeApp {
                    let before = try readBlocks(previous.id, offset: 0, end: Int.max).text
                    let after = blocks.map(\.text).joined()
                    let native = capture.kind == .nativeApp
                    let old = native ? Self.withoutTimers(before) : before
                    let new = native ? Self.withoutTimers(after) : after
                    // Ignore ticking chrome only for comparison. Keep the original bytes and their hashes together.
                    same = native && old == new
                    if !same && recent {
                        replace = access.coalesces(
                            recent: recent, editable: capture.trigger != .navigation,
                            retained: new.count >= Int(Double(old.count) * 0.65),
                            related: Self.isRefinement(of: old, by: new))
                    }
                }
            }
            if !same { try exec("SAVEPOINT snapshot") }
            if let previous, same || append || replace {
                id = previous.id
                try execute(
                    """
                    UPDATE context_revision SET last_seen_at=max(last_seen_at,?1),seen_count=seen_count+1,
                        dwell_seconds=dwell_seconds+min(60,max(0,?1-last_seen_at)),block_hashes_json=?2,
                        coverage=?3 WHERE id=?4
                    """,
                    [
                        .real(timestamp), .text(same ? previous.json : json),
                        .text(
                            same && capture.coverage != .full
                                ? previous.coverage : capture.coverage.rawValue), .number(id),
                    ])
            } else {
                try execute(
                    """
                    INSERT INTO context_source(space_key,kind,bundle_id,app_name,canonical_url,document_path,title,source_key)
                    VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(source_key) DO NOTHING
                    """,
                    [
                        .text(space), .text(capture.kind.rawValue), .text(bundle), .text(app), .text(url),
                        .text(path), .text(title), .text(sourceKey),
                    ])
                try execute(
                    """
                    INSERT INTO context_revision(source_id,captured_at,last_seen_at,trigger,coverage,
                        block_hashes_json,preview_text,total_chars)
                    SELECT id,?1,?1,?2,?3,?4,'',0 FROM context_source WHERE source_key=?5
                    """,
                    [
                        .real(timestamp), .text(capture.trigger.rawValue), .text(capture.coverage.rawValue),
                        .text(json), .text(sourceKey),
                    ])
                id = sqlite3_last_insert_rowid(try open())
            }
            if !same {
                if replace, let previous {
                    // Keep the unchanged prefix in place. The last-reference trigger refunds only orphan blocks.
                    let prior = try JSONDecoder().decode([String].self, from: Data(previous.json.utf8))
                    first = zip(prior, hashes).prefix { $0 == $1 }.count
                    try execute(
                        "DELETE FROM context_block_ref WHERE revision_id=? AND ordinal>=?",
                        [.number(id), .number(Int64(first))])
                    additions.removeFirst(first)
                }
                try store(
                    additions, startingAt: first,
                    offset: append ? previous?.chars ?? 0 : blocks.prefix(first).reduce(0) { $0 + $1.text.count },
                    revision: id, space: space)
                // If this document alone cannot fit, keep earlier revisions instead of evicting
                // the entire history and then removing the new document too.
                if try scalar("SELECT bytes FROM context_usage") > maxCompressedBytes {
                    let size =
                        try rows(
                            """
                            SELECT sum(length(zbody)) FROM context_block WHERE space_hash IN
                                (SELECT space_hash FROM context_block_ref WHERE revision_id=?)
                            """, [.number(id)]
                        ) { sqlite3_column_int64($0, 0) }.first ?? 0
                    if size > maxCompressedBytes {
                        try exec("ROLLBACK TO snapshot")
                        try prune()
                        return nil
                    }
                }
                try exec("RELEASE snapshot")
                try index(id, body: append ? nil : blocks.map(\.text).joined())
            }
            try markMutated()
            try prune()
            return try rows("SELECT \(Self.columns) FROM \(Self.joined) WHERE r.id=?", [.number(id)], summary).first
        }
    }

    private static func withoutTimers(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).filter { line in
            guard line.count < 64 else { return true }
            return line.wholeMatch(
                of:
                    /\h*(?:\d{1,2}:\d{2}(?::\d{2})?(?:\h*[ap]m)?|working for (?:\d+[hms]\h*)+|\d+[smhd] ago|just now)\h*/
                    .ignoresCase()
            ) == nil
        }.joined(separator: "\n")
    }

    /// Size alone cannot distinguish editing from switching to another document in the same window.
    private static func isRefinement(of old: String, by new: String) -> Bool {
        guard !old.isEmpty, !new.isEmpty else { return false }
        if new.hasPrefix(old) || old.hasPrefix(new) { return true }
        let minimum = (max(old.count, new.count) + 1) / 2
        let prefix = old.commonPrefix(with: new).count
        if prefix >= minimum { return true }
        var matching = prefix
        for (left, right) in zip(old.reversed(), new.reversed()) {
            if left != right { break }
            matching += 1
            if matching >= minimum { return true }
        }
        return false
    }

    private static func scrub(_ text: String) -> String {
        MemoryRiskScanner.scrubSecrets(text).scrubbed
    }

    private static func blocks(_ text: String, space: String) -> [Block] {
        var result: [Block] = []
        var start = text.startIndex
        while start < text.endIndex {
            let limit = text.index(start, offsetBy: targetBlockChars, limitedBy: text.endIndex) ?? text.endIndex
            var end = limit
            if limit < text.endIndex {
                // Allow a paragraph to grow a little across the target without shifting every later boundary.
                let upper = text.index(limit, offsetBy: targetBlockChars / 4, limitedBy: text.endIndex) ?? text.endIndex
                let tail = text[text.index(limit, offsetBy: -targetBlockChars / 2)..<limit]
                let ahead = text[limit..<upper]
                let sentenceEnd: (Character) -> Bool = { ".!?。！？".contains($0) }
                if let boundary = tail.lastIndex(where: \.isNewline) ?? ahead.firstIndex(where: \.isNewline)
                    ?? tail.lastIndex(where: sentenceEnd) ?? ahead.firstIndex(where: sentenceEnd)
                    ?? tail.lastIndex(where: \.isWhitespace)
                {
                    end = text.index(after: boundary)
                    while end < upper, text[end].isNewline { end = text.index(after: end) }
                }
            }
            let body = scrub(String(text[start..<end]))
            if !body.isEmpty {
                let hash = MemoryVault.sha256Hex(Data("\(space)\n\(body)".utf8))
                result.append(Block(hash: hash, text: body))
            }
            start = end
        }
        return result
    }

    private func store(_ blocks: [Block], startingAt first: Int, offset: Int, revision: Int64, space: String) throws {
        var start = offset
        for (index, block) in blocks.enumerated() {
            let exists = try rows("SELECT 1 FROM context_block WHERE space_hash=?", [.text(block.hash)]) { _ in true }
            if exists.isEmpty {
                let raw = Data(block.text.utf8)
                let compressed = try (raw as NSData).compressed(using: .zlib) as Data
                try execute(
                    "INSERT INTO context_block VALUES(?,?,?,?)",
                    [.text(block.hash), .text(space), .blob(compressed), .number(Int64(raw.count))])
            }
            try execute(
                "INSERT INTO context_block_ref VALUES(?,?,?,?)",
                [.number(revision), .number(Int64(first + index)), .text(block.hash), .number(Int64(start))])
            start += block.text.count
        }
        try execute("UPDATE context_revision SET total_chars=? WHERE id=?", [.number(Int64(start)), .number(revision)])
    }

    private func index(_ id: Int64, body: String?) throws {
        let text = try body ?? readBlocks(id, offset: 0, end: Int.max).text
        try execute(
            "UPDATE context_revision SET preview_text=? WHERE id=?",
            [.text(String(text.prefix(320))), .number(id)])
        try execute("DELETE FROM context_fts WHERE rowid=?", [.number(id)])
        try execute(
            """
            INSERT INTO context_fts(rowid,title,app_name,canonical_url,preview_text,body)
            SELECT r.id,s.title,s.app_name,s.canonical_url,r.preview_text,? FROM \(Self.joined) WHERE r.id=?
            """, [.text(text), .number(id)])
    }

    // MARK: - Actions - Retrieval

    private func cutoff(days: Int) -> Double {
        now().timeIntervalSince1970 - Double(min(365, max(1, days))) * 86_400
    }

    private func window(
        since: Date?, before: Date?, app: String?, kinds: Set<ContextCaptureKind>?, spaceID: UUID?,
        includeMacWide: Bool, context: MemoryAccessContext
    ) throws -> (sql: String, values: [Value])? {
        let owner = context.spaceID.flatMap(UUID.init(uuidString:))
        guard
            access.permits(
                privateSpace: context.isPrivateSpace, locked: context.isLockedSpace,
                matches: spaceID == nil || spaceID == owner),
            owner != nil || includeMacWide, kinds?.isEmpty != true, exists
        else { return nil }
        let oldest = cutoff(days: preferences().retentionPeriod.days)
        var sql = "r.last_seen_at>=? AND r.last_seen_at<? AND s.space_key IN (?,?)"
        var values: [Value] = [
            .real(max(since?.timeIntervalSince1970 ?? oldest, oldest)),
            .real(before?.timeIntervalSince1970 ?? .greatestFiniteMagnitude),
            .text(owner?.uuidString), .text(includeMacWide ? Self.macWide : nil),
        ]
        if let app = app?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty {
            sql += " AND (s.app_name=? COLLATE NOCASE OR s.bundle_id=? COLLATE NOCASE)"
            values += [.text(app), .text(app)]
        }
        if let kinds {
            sql += " AND s.kind IN (SELECT value FROM json_each(?))"
            values.append(.text(String(decoding: try JSONEncoder().encode(kinds), as: UTF8.self)))
        }
        return (sql, values)
    }

    /// Hash of the capture and exclusion settings that govern activity eligibility and digest output.
    public static func preferencesFingerprint(for preferences: ActivityWatcherPreferences) -> String {
        let apps = preferences.excludedApps.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .sorted()
        let domains = preferences.excludedDomains.map {
            $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        }.sorted()
        let parts = [
            preferences.isEnabled ? "1" : "0",
            "\(preferences.retentionPeriod.days)",
            apps.joined(separator: "\u{1F}"),
            domains.joined(separator: "\u{1F}"),
        ]
        return MemoryVault.sha256Hex(Data(parts.joined(separator: "\u{1E}").utf8))
    }

    /// Monotonic counter invalidated on capture inserts/updates, deletions, retention rollovers, and exclusion changes.
    public func activityGeneration() throws -> UInt64 {
        _ = syncPreferencesGeneration()
        if let dbGeneration { return dbGeneration &+ preferencesGeneration }
        guard exists else { return preferencesGeneration }
        let stored = UInt64(max(0, try scalar("SELECT generation FROM context_meta WHERE id=1")))
        dbGeneration = stored
        return stored &+ preferencesGeneration
    }

    private func syncPreferencesGeneration() -> String {
        let current = Self.preferencesFingerprint(for: preferences())
        if let lastPreferencesFingerprint, lastPreferencesFingerprint != current {
            preferencesGeneration &+= 1
            digestCache.removeAll()
        }
        lastPreferencesFingerprint = current
        return current
    }

    private func markMutated() throws {
        guard !transactionBumpedGeneration else { return }
        try execute("UPDATE context_meta SET generation=generation+1 WHERE id=1")
        transactionBumpedGeneration = true
    }

    /// Select metadata only, even for web pages and native apps. The preview column is intentionally blank.
    public func activityDigest(
        context: MemoryAccessContext, preferences: MemoryLearningPreferences, since: Date? = nil, maxTokens: Int = 1_200
    ) throws -> ContextActivityDigest {
        guard preferences.learnFromActivity, !context.blocked, maxTokens > 0,
            let filter = try window(
                since: since, before: nil, app: nil, kinds: [.webPage, .nativeApp], spaceID: nil,
                includeMacWide: context.spaceID == nil, context: context)
        else { return ContextActivityDigest(revisions: []) }
        let currentPrefs = self.preferences()
        let prefsFingerprint = syncPreferencesGeneration()
        let generation = try activityGeneration()
        let retentionDays = currentPrefs.retentionPeriod.days
        let oldest = cutoff(days: retentionDays)
        let effectiveSince = max(since?.timeIntervalSince1970 ?? oldest, oldest)
        let cacheKey = DigestCacheKey(
            scopeKey: context.spaceID.flatMap(UUID.init(uuidString:))?.uuidString ?? Self.macWide,
            sinceBucket: since == nil ? Int64(floor(effectiveSince / 86_400)) : Int64(floor(effectiveSince)),
            usesDayBucket: since == nil,
            maxTokens: min(1_200, maxTokens),
            retentionDays: retentionDays,
            preferencesFingerprint: prefsFingerprint)
        if let cached = digestCache[cacheKey], cached.generation == generation {
            spy?.recordIndexOperation("context:digest-cache-hit")
            return cached.digest
        }
        spy?.recordIndexOperation("context:digest-scan")
        let columns = Self.metadataColumns + ",'',r.total_chars"
        let revisions = try rows(
            """
            SELECT \(columns) FROM \(Self.joined) WHERE \(filter.sql)
            ORDER BY r.last_seen_at DESC,r.id DESC LIMIT 50000
            """, filter.values, summary)
        let digest = ContextActivityDigest(revisions: revisions, maxTokens: maxTokens)
        if digestCache.count >= 32 { digestCache.removeAll() }
        digestCache[cacheKey] = CachedDigest(generation: generation, digest: digest)
        return digest
    }

    public func recent(
        limit: Int = 50, since: Date? = nil, before: Date? = nil, app: String? = nil,
        kinds: Set<ContextCaptureKind>? = nil, spaceID: UUID? = nil, includeMacWide: Bool = true,
        context: MemoryAccessContext
    ) throws -> [ContextRevisionSummary] {
        guard limit > 0,
            let filter = try window(
                since: since, before: before, app: app, kinds: kinds,
                spaceID: spaceID, includeMacWide: includeMacWide, context: context)
        else { return [] }
        return try rows(
            """
            SELECT \(Self.columns) FROM \(Self.joined) WHERE \(filter.sql)
            ORDER BY r.last_seen_at DESC,r.id DESC LIMIT ?
            """, filter.values + [.number(Int64(limit))], summary)
    }

    public func search(
        query: String, limit: Int = 20, since: Date? = nil, app: String? = nil, kinds: Set<ContextCaptureKind>? = nil,
        spaceID: UUID? = nil, includeMacWide: Bool = true, context: MemoryAccessContext
    ) throws -> [ContextSearchHit] {
        guard limit > 0,
            let filter = try window(
                since: since, before: nil, app: app, kinds: kinds,
                spaceID: spaceID, includeMacWide: includeMacWide, context: context)
        else { return [] }
        let expressions = MemorySearchIndex.matchExpressions(
            for: query, columns: "{title app_name canonical_url preview_text body}")
        let instant = now()
        var hits: [Int64: ContextSearchHit] = [:]
        for (tier, expression) in expressions.enumerated() {
            let matches = try rows(
                """
                SELECT \(Self.columns),bm25(context_fts,3,2,1.5,1,1)
                FROM \(Self.joined) JOIN context_fts ON r.id=context_fts.rowid
                WHERE context_fts MATCH ? AND \(filter.sql) ORDER BY 18,r.last_seen_at DESC LIMIT ?
                """, [.text(expression)] + filter.values + [.number(Int64(max(40, min(500, limit) * 3)))]
            ) { row in
                (try summary(row), -sqlite3_column_double(row, 17))
            }
            for (revision, rank) in matches where hits[revision.id] == nil {
                let age = max(0, instant.timeIntervalSince(revision.lastSeenAt))
                let score =
                    min(rank, 25) + 2 * exp(-age / (72 * 3600)) + min(1, revision.dwellSeconds / 300)
                    + max(0, 2 - Double(tier) * 0.5)
                hits[revision.id] = ContextSearchHit(revision: revision, snippet: revision.previewText, score: score)
            }
            if hits.count >= limit { break }
        }
        return Array(
            hits.values.sorted {
                ($0.score, $0.revision.lastSeenAt, $0.revision.id) > ($1.score, $1.revision.lastSeenAt, $1.revision.id)
            }.prefix(limit))
    }

    public func readRevision(
        id: Int64, offset: Int = 0, maxChars: Int = 12_000, context: MemoryAccessContext
    ) throws -> ContextRevisionText? {
        guard offset >= 0, maxChars > 0,
            let filter = try window(
                since: nil, before: nil, app: nil, kinds: nil, spaceID: nil,
                includeMacWide: true, context: context)
        else { return nil }
        return try transaction(immediate: false) {
            guard
                let total = try rows(
                    "SELECT r.total_chars FROM \(Self.joined) WHERE \(filter.sql) AND r.id=?",
                    filter.values + [.number(id)], { Int(sqlite3_column_int64($0, 0)) }
                ).first,
                offset <= total
            else { return nil }
            let end = offset + min(maxChars, total - offset)
            let (text, pieceChars) = try readBlocks(id, offset: offset, end: end)
            guard pieceChars == end - offset else { throw Failure.corruptData }
            return ContextRevisionText(
                revisionId: id, text: text, offset: offset, nextOffset: end < total ? end : nil,
                totalChars: total, hasMore: end < total)
        }
    }

    private func readBlocks(_ id: Int64, offset: Int, end: Int) throws -> (text: String, pieceChars: Int) {
        let pieces = try rows(
            """
            SELECT b.zbody,b.raw_len,ref.char_start FROM context_block_ref ref
            JOIN context_block b ON ref.space_hash=b.space_hash
            JOIN context_revision r ON r.id=ref.revision_id
            JOIN context_source s ON s.id=r.source_id AND s.space_key=b.space_key
            WHERE ref.revision_id=?1 AND ref.char_start>=(
                SELECT max(char_start) FROM context_block_ref WHERE revision_id=?1 AND char_start<=?2)
                AND ref.char_start<?3 ORDER BY ref.char_start
            """, [.number(id), .number(Int64(offset)), .number(Int64(end))]
        ) { row in
            guard let bytes = sqlite3_column_blob(row, 0) else { throw Failure.corruptData }
            let compressed = NSData(bytes: bytes, length: Int(sqlite3_column_bytes(row, 0)))
            let raw = try compressed.decompressed(using: .zlib)
            guard raw.length == Int(sqlite3_column_int64(row, 1)),
                let body = String(data: raw as Data, encoding: .utf8)
            else { throw Failure.corruptData }
            let start = Int(sqlite3_column_int64(row, 2))
            return body.prefix(end - start).dropFirst(max(0, offset - start))
        }
        let pieceChars = pieces.reduce(0) { $0 + $1.count }
        return (pieces.joined(), pieceChars)
    }

    public func overview(
        since: Date? = nil, before: Date? = nil, app: String? = nil, kinds: Set<ContextCaptureKind>? = nil,
        context: MemoryAccessContext
    ) throws -> ContextOverview {
        guard
            let filter = try window(
                since: since, before: before, app: app, kinds: kinds,
                spaceID: nil, includeMacWide: true, context: context)
        else { return .empty }
        let groups = try rows(
            """
            SELECT coalesce(nullif(s.app_name,''),s.bundle_id),count(*),min(r.captured_at),max(r.last_seen_at)
            FROM \(Self.joined) WHERE \(filter.sql) GROUP BY 1 ORDER BY 2 DESC,1
            """, filter.values
        ) { row in
            (
                app: ActivityOverview.App(
                    appName: string(row, 0), count: Int(sqlite3_column_int64(row, 1)),
                    emptyTextCount: 0), first: date(row, 2), last: date(row, 3)
            )
        }
        guard !groups.isEmpty else { return .empty }
        let entries = try recent(limit: 6, since: since, before: before, app: app, kinds: kinds, context: context)
        return ActivityOverview(
            total: groups.reduce(0) { $0 + $1.app.count }, emptyTextCount: 0,
            oldest: groups.map(\.first).min(), newest: groups.map(\.last).max(), appCount: groups.count,
            apps: groups.map(\.app),
            recent: entries.map {
                ActivityOverview.Entry(
                    lastSeenAt: $0.lastSeenAt, appName: $0.appName.isEmpty ? $0.bundleID : $0.appName,
                    windowTitle: String($0.title.prefix(100)), summaryText: String($0.previewText.prefix(200)))
            })
    }

    // MARK: - Actions - Forgetting and retention

    private static func snapshotKey(_ source: String, _ hashes: String) -> String {
        MemoryVault.sha256Hex(Data("\(source)\n\(hashes)".utf8))
    }

    private func forgotten(_ key: String) throws -> Bool {
        try !rows("SELECT 1 FROM context_tombstone WHERE source_key_hash=?", [.text(key)]) { _ in true }.isEmpty
    }

    public func forgetRevision(id: Int64) throws {
        guard exists else { return }
        var deleted = false
        try transaction {
            guard
                let key = try rows(
                    """
                    SELECT s.source_key,r.block_hashes_json FROM \(Self.joined) WHERE r.id=?
                    """, [.number(id)], { Self.snapshotKey(string($0, 0), string($0, 1)) }
                ).first
            else { return }
            try execute(
                "INSERT OR REPLACE INTO context_tombstone VALUES(?,?)",
                [.text(key), .real(now().timeIntervalSince1970)])
            try execute("DELETE FROM context_revision WHERE id=?", [.number(id)])
            try markMutated()
            deleted = true
        }
        if deleted { try compactAndScrubDisk(wipeAllFTS: false) }
    }

    public func forgetSource(id: Int64) throws {
        guard exists else { return }
        var deleted = false
        try transaction {
            let before = try scalar("SELECT count(*) FROM context_revision")
            try execute(
                """
                INSERT OR REPLACE INTO context_tombstone SELECT source_key,? FROM context_source WHERE id=?
                """, [.real(now().timeIntervalSince1970), .number(id)])
            try execute("DELETE FROM context_revision WHERE source_id=?", [.number(id)])
            deleted = (try scalar("SELECT count(*) FROM context_revision")) < before
            if deleted { try markMutated() }
        }
        if deleted { try compactAndScrubDisk(wipeAllFTS: false) }
    }

    /// Removes every captured revision, source, and orphan block belonging to `spaceID` and scrubs FTS5/WAL residue.
    public func delete(spaceID: UUID) throws {
        guard exists else { return }
        var deleted = false
        try transaction {
            let before = try scalar("SELECT count(*) FROM context_revision")
            try execute(
                """
                DELETE FROM context_revision WHERE source_id IN
                    (SELECT id FROM context_source WHERE space_key=?)
                """, [.text(spaceID.uuidString)])
            try execute("DELETE FROM context_source WHERE space_key=?", [.text(spaceID.uuidString)])
            deleted = (try scalar("SELECT count(*) FROM context_revision")) < before
            if deleted { try markMutated() }
        }
        if deleted { try compactAndScrubDisk(wipeAllFTS: false) }
    }

    /// Removes revisions last seen before `cutoff`, returning the count removed, and scrubs FTS5/WAL residue.
    @discardableResult
    public func delete(olderThan cutoff: Date) throws -> Int {
        guard exists else { return 0 }
        var removed = 0
        try transaction {
            let before = try scalar("SELECT count(*) FROM context_revision")
            try execute("DELETE FROM context_revision WHERE last_seen_at<?", [.real(cutoff.timeIntervalSince1970)])
            removed = Int(before - (try scalar("SELECT count(*) FROM context_revision")))
            if removed > 0 { try markMutated() }
        }
        if removed > 0 { try compactAndScrubDisk(wipeAllFTS: false) }
        return removed
    }

    /// Removes revisions older than the configured retention window, even when capture is paused or turned off.
    @discardableResult
    public func pruneExpired(retentionDays: Int? = nil) throws -> Int {
        guard exists else { return 0 }
        let days = max(1, retentionDays ?? preferences().retentionPeriod.days)
        let cutoff = now().addingTimeInterval(-Double(days) * 86_400)
        return try delete(olderThan: cutoff)
    }

    /// Link the session's vault once at startup. Existing full-history clearing also uses this link.
    public func linkActivityMemory(to vault: MemoryVault?) {
        activityVault = vault
    }

    public func clearAll() async throws {
        try await delete(since: nil)
    }

    public func delete(since: Date?) async throws {
        var failure: (any Error)?
        do { try deleteHistory(since: since) } catch { failure = error }
        if since == nil { try await activityVault?.forgetNotes(fromSourceKind: .activity) }
        if let failure { throw failure }
    }

    /// Explicitly clearing all history also resets forgotten-source suppression and scrubs FTS5/WAL residue on disk.
    private func deleteHistory(since: Date?) throws {
        guard exists else { return }
        var removed = false
        try transaction {
            if let since {
                let before = try scalar("SELECT count(*) FROM context_revision")
                try execute("DELETE FROM context_revision WHERE last_seen_at>=?", [.real(since.timeIntervalSince1970)])
                removed = (try scalar("SELECT count(*) FROM context_revision")) < before
                if removed { try markMutated() }
            } else {
                try execute("DELETE FROM context_revision")
                try execute("DELETE FROM context_tombstone")
                try markMutated()
                removed = true
            }
        }
        if since == nil {
            try compactAndScrubDisk(wipeAllFTS: true)
        } else if removed {
            try compactAndScrubDisk(wipeAllFTS: false)
        }
    }

    /// Purges FTS5 deleted-term segments and freed SQLite/WAL pages so cleared or forgotten words cannot linger on disk.
    private func compactAndScrubDisk(wipeAllFTS: Bool) throws {
        try transaction {
            try exec(
                """
                DELETE FROM context_block WHERE NOT EXISTS(
                    SELECT 1 FROM context_block_ref WHERE space_hash=context_block.space_hash);
                UPDATE context_usage SET bytes=(SELECT coalesce(sum(length(zbody)),0) FROM context_block);
                """)
        }
        if wipeAllFTS {
            try exec("INSERT INTO context_fts(context_fts) VALUES('delete-all')")
        } else {
            try exec("INSERT INTO context_fts(context_fts) VALUES('optimize')")
        }
        try exec("VACUUM")
        try exec("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    private func prune() throws {
        let excess = try scalar("SELECT count(*) FROM context_revision") - Int64(maxRevisions)
        if excess > 0 {
            try execute(
                """
                DELETE FROM context_revision WHERE id IN
                    (SELECT id FROM context_revision ORDER BY last_seen_at,id LIMIT ?)
                """, [.number(excess)])
            try markMutated()
        }
        while try scalar("SELECT bytes FROM context_usage") > maxCompressedBytes {
            try execute(
                """
                DELETE FROM context_revision WHERE id=(SELECT id FROM context_revision ORDER BY last_seen_at,id LIMIT 1)
                """)
            try markMutated()
        }
    }

    public func stats() throws -> ContextStoreStats {
        let empty = ContextStoreStats(
            revisionCount: 0, blockCount: 0, databaseBytes: 0, compressedBytes: 0,
            uncompressedChars: 0, oldestTimestamp: nil, newestTimestamp: nil)
        guard exists else { return empty }
        let summary = try rows(
            """
            SELECT count(*),sum(total_chars),min(captured_at),max(last_seen_at),
                (SELECT count(*) FROM context_block),(SELECT bytes FROM context_usage)
            FROM context_revision
            """, []
        ) { row in
            let bytes = ["", "-wal", "-shm"].reduce(Int64(0)) { total, suffix in
                var info = stat()
                return lstat(databaseURL.path + suffix, &info) == 0 ? total + info.st_size : total
            }
            let count = Int(sqlite3_column_int64(row, 0))
            return ContextStoreStats(
                revisionCount: count, blockCount: Int(sqlite3_column_int64(row, 4)),
                databaseBytes: bytes, compressedBytes: sqlite3_column_int64(row, 5),
                uncompressedChars: Int(sqlite3_column_int64(row, 1)),
                oldestTimestamp: count == 0 ? nil : date(row, 2), newestTimestamp: count == 0 ? nil : date(row, 3))
        }
        return summary.first ?? empty
    }

    // MARK: - Actions - SQLite

    public func relieveMemoryPressure() {
        digestCache.removeAll()
        dbGeneration = nil
        if handle.close() { spy?.recordIndexOperation("context:close") }
    }

    private func open() throws -> OpaquePointer {
        if let db = handle.pointer { return db }
        let parent = databaseURL.deletingLastPathComponent()
        let path = databaseURL.path
        guard databaseURL.isFileURL, !path.contains("\0") else {
            throw ActivityMemoryStoreError.invalidDatabasePath(path)
        }
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(parent.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw ActivityMemoryStoreError.invalidDatabasePath(parent.path)
        }
        // Set the mode before SQLite creates the WAL and shared-memory files, which inherit it.
        let descriptor = Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ActivityMemoryStoreError.invalidDatabasePath(path) }
        let valid =
            fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
            && info.st_nlink == 1 && fchmod(descriptor, 0o600) == 0
        Darwin.close(descriptor)
        guard valid else { throw ActivityMemoryStoreError.invalidDatabasePath(path) }
        spy?.recordIndexOperation("context:open")
        var pointer: OpaquePointer?
        guard let resolved = realpath(parent.path, nil) else {
            throw ActivityMemoryStoreError.invalidDatabasePath(path)
        }
        defer { free(resolved) }
        let filename = String(cString: resolved) + "/" + databaseURL.lastPathComponent
        let code = sqlite3_open_v2(filename, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
        guard code == SQLITE_OK, let pointer else {
            sqlite3_close(pointer)
            throw ActivityMemoryStoreError.sqlite(code: code, message: "Could not open context database")
        }
        handle.pointer = pointer
        sqlite3_busy_timeout(pointer, 5000)
        do {
            try exec(Self.schema)
            try migrateSearchIndex()
            return pointer
        } catch {
            handle.close()
            throw error
        }
    }

    /// Earlier indexes kept a second, uncompressed copy of each revision in the FTS content table.
    /// Rebuild from the canonical blocks in one transaction, including revisions missing from the old index.
    private func migrateSearchIndex() throws {
        guard try scalar("SELECT count(*) FROM sqlite_schema WHERE name='context_fts_content'") != 0 else { return }
        try transaction {
            try exec("DROP TABLE context_fts")
            try exec(Self.searchSchema)
            let revisions = try rows("SELECT id,total_chars FROM context_revision", []) {
                (sqlite3_column_int64($0, 0), Int(sqlite3_column_int64($0, 1)))
            }
            for (id, chars) in revisions {
                let body = try readBlocks(id, offset: 0, end: Int.max)
                guard body.pieceChars == chars else { throw Failure.corruptData }
                try index(id, body: body.text)
            }
        }
        try compactAndScrubDisk(wipeAllFTS: false)
    }

    private func transaction<T>(immediate: Bool = true, _ body: () throws -> T) throws -> T {
        try exec(immediate ? "BEGIN IMMEDIATE" : "BEGIN")
        transactionBumpedGeneration = false
        do {
            let result = try body()
            try exec("COMMIT")
            if transactionBumpedGeneration {
                if let dbGeneration { self.dbGeneration = dbGeneration &+ 1 }
                digestCache.removeAll()
                transactionBumpedGeneration = false
            }
            return result
        } catch {
            transactionBumpedGeneration = false
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func exec(_ sql: String) throws {
        let db = try open()
        let code = sqlite3_exec(db, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw sqliteError(db, code) }
    }

    private func sqliteError(_ db: OpaquePointer, _ code: Int32) -> ActivityMemoryStoreError {
        .sqlite(code: code, message: String(cString: sqlite3_errmsg(db)))
    }

    private func scalar(_ sql: String) throws -> Int64 {
        try rows(sql, []) { sqlite3_column_int64($0, 0) }.first ?? 0
    }

    private func execute(_ sql: String, _ values: [Value] = []) throws {
        _ = try rows(sql, values) { _ in () }
    }

    private func rows<T>(_ sql: String, _ values: [Value], _ read: (OpaquePointer) throws -> T) throws -> [T] {
        let db = try open()
        let statement: OpaquePointer
        if let cached = handle.statementCache[sql] {
            statement = cached
        } else {
            var prepared: OpaquePointer?
            let code = sqlite3_prepare_v2(db, sql, -1, &prepared, nil)
            guard code == SQLITE_OK, let prepared else { throw sqliteError(db, code) }
            handle.statementCache[sql] = prepared
            statement = prepared
        }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let slot = Int32(index + 1)
            let code: Int32
            switch value {
            case .text(let text?):
                code = text.withCString {
                    sqlite3_bind_text64(statement, slot, $0, UInt64(text.utf8.count), transient, UInt8(SQLITE_UTF8))
                }
            case .text(nil): code = sqlite3_bind_null(statement, slot)
            case .number(let number): code = sqlite3_bind_int64(statement, slot, number)
            case .real(let number): code = sqlite3_bind_double(statement, slot, number)
            case .blob(let bytes):
                code = bytes.withUnsafeBytes {
                    sqlite3_bind_blob64(statement, slot, $0.baseAddress, UInt64($0.count), transient)
                }
            }
            guard code == SQLITE_OK else { throw sqliteError(db, code) }
        }
        var results: [T] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { return results }
            guard code == SQLITE_ROW else { throw sqliteError(db, code) }
            results.append(try read(statement))
        }
    }

    private func string(_ row: OpaquePointer, _ column: Int32) -> String {
        guard let bytes = sqlite3_column_text(row, column) else { return "" }
        return String(
            decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(row, column))), as: UTF8.self)
    }

    private func date(_ row: OpaquePointer, _ column: Int32) -> Date {
        Date(timeIntervalSince1970: sqlite3_column_double(row, column))
    }

    private func summary(_ row: OpaquePointer) throws -> ContextRevisionSummary {
        guard let kind = ContextCaptureKind(rawValue: string(row, 3)),
            let trigger = ContextCaptureTrigger(rawValue: string(row, 13)),
            let coverage = ContextCoverage(rawValue: string(row, 14))
        else { throw Failure.corruptData }
        return ContextRevisionSummary(
            id: sqlite3_column_int64(row, 0), sourceID: sqlite3_column_int64(row, 1),
            spaceID: UUID(uuidString: string(row, 2)), kind: kind, bundleID: string(row, 4), appName: string(row, 5),
            canonicalURL: sqlite3_column_type(row, 6) == SQLITE_NULL ? nil : string(row, 6),
            documentPath: sqlite3_column_type(row, 7) == SQLITE_NULL ? nil : string(row, 7),
            title: string(row, 8), capturedAt: date(row, 9), lastSeenAt: date(row, 10),
            seenCount: Int(sqlite3_column_int64(row, 11)), dwellSeconds: sqlite3_column_double(row, 12),
            trigger: trigger, coverage: coverage, previewText: string(row, 15),
            totalChars: Int(sqlite3_column_int64(row, 16)))
    }
}
