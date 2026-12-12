#if DEBUG
import CryptoKit
import Foundation
import Observation
import OSLog

/// High-level record stream kind for Debug-only utilization & friction observability.
public enum FrictionKind: String, Codable, Sendable {
    case meta
    case intent
    case effect
    case cost
    case mark
}

/// Surface vocabulary aligned with `UXFlowGate` surface codes (`0..6`).
public enum FrictionSurface: Int, Codable, Sendable {
    case page = 0
    case commandBar = 1
    case ask = 2
    case routines = 3
    case activity = 4
    case sheet = 5
    case overview = 6
    case find = 7
    case switcher = 8
}

/// Closed outcome taxonomy (no free-text error dumps).
public enum FrictionOutcome: String, Codable, Sendable {
    case ok
    case noop
    case failed
    case cancelled
    case abandoned
    case fallback
    case timeout
    case crashed
    case blocked
    case evicted
    case steered
    case queued
    case retried
    case stopped
}

/// Closed HUD classification so raw HUD strings (which may include tab titles) never serialize.
public enum FrictionHUDCategory: String, Codable, Sendable {
    case reopened
    case copied
    case saved
    case muted
    case zoom
    case shields
    case engine
    case space
    case device
    case ask
    case routine
    case unavailable
    case error
    case undo
    case other

    public static func classify(_ message: String) -> FrictionHUDCategory {
        let lower = message.lowercased()
        if lower.contains("not available") || lower.contains("unavailable") { return .unavailable }
        if lower.contains("reopen") { return .reopened }
        if lower.contains("copied") || lower.contains("copy") { return .copied }
        if lower.contains("undo") || lower.contains("undid") { return .undo }
        if lower.contains("mute") || lower.contains("audio") { return .muted }
        if lower.contains("zoom") || lower.contains("%") { return .zoom }
        if lower.contains("shield") || lower.contains("block") { return .shields }
        if lower.contains("compat") || lower.contains("engine") || lower.contains("webkit") { return .engine }
        if lower.contains("space") || lower.contains("private") || lower.contains("lock") { return .space }
        if lower.contains("device") || lower.contains("sent to") || lower.contains("reclaim") { return .device }
        if lower.contains("routine") || lower.contains("watch") { return .routine }
        if lower.contains("ask") || lower.contains("thread") || lower.contains("handoff") { return .ask }
        if lower.contains("save") || lower.contains("later") || lower.contains("bookmark") { return .saved }
        if lower.contains("fail") || lower.contains("error") || lower.contains("couldn") { return .error }
        return .other
    }
}

/// Closed Ask lifecycle phase.
public enum FrictionAskPhase: String, Codable, Sendable {
    case submit
    case queue
    case steer
    case firstOutput
    case complete
    case stop
    case retry
    case fallback
    case toolError
    case providerSwitch
    case error
    case blocked
}

/// Closed navigation / engine lifecycle phase.
public enum FrictionNavPhase: String, Codable, Sendable {
    case start
    case commit
    case finish
    case fail
    case crash
    case retry
    case engineSwap
}

/// Single JSONL telemetry line. Closed typed fields prevent accidental URL/title/prompt leaks.
public struct FrictionRecord: Codable, Sendable, Equatable {
    public let t: Int64
    public let seq: Int
    public let k: FrictionKind
    public let n: String
    public let aid: Int?
    public let pid: Int?
    public let ok: Bool?
    public let out: FrictionOutcome?
    public let d: Int?
    public let sf: Int?
    public let tab: String?
    public let sp: String?
    public let site: String?
    public let eng: String?
    public let sev: Int?
    public let cnt: Int?
    public let hash: String?
    public let hud: FrictionHUDCategory?
    public let p: Int?
    public let meta: [String: String]?

    public init(
        t: Int64,
        seq: Int,
        k: FrictionKind,
        n: String,
        aid: Int? = nil,
        pid: Int? = nil,
        ok: Bool? = nil,
        out: FrictionOutcome? = nil,
        d: Int? = nil,
        sf: Int? = nil,
        tab: String? = nil,
        sp: String? = nil,
        site: String? = nil,
        eng: String? = nil,
        sev: Int? = nil,
        cnt: Int? = nil,
        hash: String? = nil,
        hud: FrictionHUDCategory? = nil,
        p: Int? = nil,
        meta: [String: String]? = nil
    ) {
        self.t = t
        self.seq = seq
        self.k = k
        self.n = n
        self.aid = aid
        self.pid = pid
        self.ok = ok
        self.out = out
        self.d = d
        self.sf = sf
        self.tab = tab
        self.sp = sp
        self.site = site
        self.eng = eng
        self.sev = sev
        self.cnt = cnt
        self.hash = hash
        self.hud = hud
        self.p = p
        self.meta = meta
    }
}

/// Bounded off-main JSONL writer with lazy file creation, rotation (4 MiB), retention pruning (7d / 32 MiB),
/// and backup exclusion.
private final class FrictionDiskWriter: @unchecked Sendable {
    private let directory: URL
    private let sessionTag: String
    private let queue = DispatchQueue(label: "app.ohm.friction.writer", qos: .utility)
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let maxFileBytes: UInt64 = 4 * 1024 * 1024
    private let maxRetentionBytes: UInt64 = 32 * 1024 * 1024
    private let maxRetentionDays: TimeInterval = 7 * 24 * 60 * 60
    private let maxPending = 1024

    private let lock = NSLock()
    private var pendingCount = 0
    private var _droppedCount = 0

    // Accessed strictly on `queue`:
    private var fileHandle: FileHandle?
    private var currentFileURL: URL?
    private var currentBytes: UInt64 = 0
    private var partIndex = 0
    private var didPrune = false

    init(directory: URL, sessionTag: String) {
        self.directory = directory
        self.sessionTag = sessionTag
    }

    var droppedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _droppedCount
    }

    func enqueue(_ record: FrictionRecord) {
        lock.lock()
        if pendingCount >= maxPending {
            _droppedCount += 1
            lock.unlock()
            return
        }
        pendingCount += 1
        lock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.lock.lock()
                self.pendingCount = max(0, self.pendingCount - 1)
                self.lock.unlock()
            }
            self.writeOnQueue(record)
        }
    }

    func flushSync() {
        queue.sync {
            try? self.fileHandle?.synchronize()
        }
    }

    func closeSync() {
        queue.sync {
            try? self.fileHandle?.synchronize()
            try? self.fileHandle?.close()
            self.fileHandle = nil
        }
    }

    private func writeOnQueue(_ record: FrictionRecord) {
        guard var data = try? encoder.encode(record) else { return }
        data.append(0x0A) // newline

        if fileHandle == nil || (currentBytes + UInt64(data.count) > maxFileBytes) {
            rotateFileOnQueue()
        }
        guard let handle = fileHandle else { return }
        do {
            try handle.write(contentsOf: data)
            currentBytes += UInt64(data.count)
        } catch {
            try? handle.close()
            fileHandle = nil
        }
    }

    private func rotateFileOnQueue() {
        if let existing = fileHandle {
            try? existing.synchronize()
            try? existing.close()
            fileHandle = nil
        }

        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var dirURL = directory
            try? dirURL.setResourceValues(values)
        }

        if !didPrune {
            didPrune = true
            pruneOldFilesOnQueue()
        }

        partIndex += 1
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        let day = df.string(from: Date())
        let suffix = partIndex == 1 ? "" : "-p\(partIndex)"
        let url = directory.appendingPathComponent("friction-\(day)-\(sessionTag)\(suffix).jsonl")
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        var res = URLResourceValues()
        res.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(res)

        fileHandle = try? FileHandle(forWritingTo: url)
        _ = try? fileHandle?.seekToEnd()
        currentFileURL = url
        currentBytes = (try? fm.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
    }

    private func pruneOldFilesOnQueue() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let now = Date()
        var entries: [(url: URL, mtime: Date, size: UInt64)] = []
        for url in urls where url.pathExtension == "jsonl" {
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let mtime = vals?.contentModificationDate ?? .distantPast
            let size = UInt64(max(0, vals?.fileSize ?? 0))
            if now.timeIntervalSince(mtime) > maxRetentionDays {
                try? fm.removeItem(at: url)
            } else {
                entries.append((url, mtime, size))
            }
        }

        entries.sort { $0.mtime < $1.mtime }
        var total = entries.reduce(UInt64(0)) { $0 + $1.size }
        for entry in entries where total > maxRetentionBytes {
            try? fm.removeItem(at: entry.url)
            total = total >= entry.size ? total - entry.size : 0
        }
    }
}

/// Modular, Debug-only utilization and friction recorder shared across macOS, iOS, and iPadOS.
///
/// Rip-out contract: this file (plus the two platform hook files and ~20 single `#if DEBUG` hook lines)
/// owns 100% of the subsystem. Compiled out completely in Release builds.
@MainActor
public final class DebugFrictionRecorder {
    public static let shared = DebugFrictionRecorder()

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Ohm/friction", isDirectory: true)
    }

    /// True unless disabled by demo/ephemeral/capture/XCTest environments or `OHM_DEBUG_FRICTION=0`.
    public let isEnabled: Bool
    public let logDirectory: URL
    public let logPrivateStructural: Bool
    public let stripSites: Bool

    private let platformName: String
    private let sessionTag: String
    private let sessionSalt: String
    private let startInstant = ContinuousClock.now
    private let logger = Logger(subsystem: "app.ohm.friction", category: "events")
    private let writer: FrictionDiskWriter?

    private var seq = 0
    private var nextAttemptID = 1
    private var didEmitHeader = false
    private var isPrivateActive = false
    private var isAppActive = true

    private var tabOrdinals: [UUID: String] = [:]
    private var spaceOrdinals: [UUID: String] = [:]
    private var nextTabOrdinal = 1
    private var nextSpaceOrdinal = 1

    private var ringBuffer: [FrictionRecord] = []
    private let ringCapacity = 512

    // Live correlation & mark state
    public private(set) var activeAttemptID: Int?
    public private(set) var lastIntentTimestampMs: Int64 = -10_000
    public private(set) var lastIntentAttemptID: Int?
    public private(set) var lastIntentName: String?
    public private(set) var lastActivityTimestampMs: Int64 = -10_000
    private var lastMarkTimestampMs: Int64 = -10_000
    private var lastMarkSeverity = 0

    // Nav start timestamps keyed by per-launch tab ordinal for commit/finish latency
    private var navStartMsByTab: [String: (ms: Int64, aid: Int?)] = [:]
    // Ask submit timestamps keyed by assistant message UUID for TTFT & total latency
    private var askAttemptByMessageID: [UUID: (aid: Int, submitMs: Int64, didFirstOutput: Bool)] = [:]

    public convenience init() {
        let args = ProcessInfo.processInfo.arguments
        let env = ProcessInfo.processInfo.environment
        let isAutomatedRun = args.contains("--demo")
            || args.contains("--demo-state")
            || args.contains { $0.hasPrefix("--demo-state=") }
            || args.contains("--ephemeral")
            || args.contains("--capture-to")
            || env["OHM_DEMO"] == "1"
            || env["XCTestConfigurationFilePath"] != nil
            || env["OHM_DEBUG_FRICTION"] == "0"

        #if os(macOS)
        let platform = "macOS"
        #elseif os(iOS)
        let platform = "iOS"
        #else
        let platform = "unknown"
        #endif

        self.init(
            directory: Self.defaultDirectory,
            platform: platform,
            enabledOverride: !isAutomatedRun,
            logPrivateStructural: env["OHM_DEBUG_LOG_PRIVATE_STRUCTURAL"] == "1",
            stripSites: env["OHM_DEBUG_FRICTION_STRIP_SITES"] == "1"
        )
    }

    public init(
        directory: URL,
        platform: String,
        enabledOverride: Bool,
        logPrivateStructural: Bool = false,
        stripSites: Bool = false
    ) {
        self.logDirectory = directory
        self.platformName = platform
        self.isEnabled = enabledOverride
        self.logPrivateStructural = logPrivateStructural
        self.stripSites = stripSites
        self.sessionTag = String(UUID().uuidString.prefix(8)).lowercased()
        self.sessionSalt = UUID().uuidString
        self.writer = enabledOverride ? FrictionDiskWriter(directory: directory, sessionTag: sessionTag) : nil
        self.ringBuffer.reserveCapacity(ringCapacity)
    }

    // MARK: - Monotonic Time & Ordinals

    public var elapsedMs: Int64 {
        let dur = ContinuousClock.now - startInstant
        let secs = dur.components.seconds
        let attos = dur.components.attoseconds
        return secs * 1000 + attos / 1_000_000_000_000_000
    }

    public var recentEvents: [FrictionRecord] { ringBuffer }
    public var droppedEventCount: Int { writer?.droppedCount ?? 0 }
    public var shouldSampleHitch: Bool {
        guard isEnabled, isAppActive else { return false }
        return (elapsedMs - lastActivityTimestampMs) <= 2_500 || !navStartMsByTab.isEmpty || !askAttemptByMessageID.isEmpty
    }

    public func tabOrdinal(_ id: UUID?) -> String? {
        guard let id else { return nil }
        if let existing = tabOrdinals[id] { return existing }
        let label = "t\(nextTabOrdinal)"
        nextTabOrdinal += 1
        tabOrdinals[id] = label
        return label
    }

    public func spaceOrdinal(_ id: UUID?) -> String? {
        guard let id else { return nil }
        if let existing = spaceOrdinals[id] { return existing }
        let label = "s\(nextSpaceOrdinal)"
        nextSpaceOrdinal += 1
        spaceOrdinals[id] = label
        return label
    }

    public func safeSite(for url: URL?) -> String? {
        guard !stripSites, let url else { return nil }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        let rawHost = (url.host ?? "").lowercased()
        if rawHost == "localhost" || rawHost == "127.0.0.1" || rawHost == "::1" {
            return "localhost"
        }
        let etld = PublicSuffix.etldPlusOne(for: url)
        return etld.isEmpty ? nil : etld
    }

    public func safeSite(forURLString urlString: String?) -> String? {
        guard let urlString, let url = URL(string: urlString) else { return nil }
        return safeSite(for: url)
    }

    public func saltedPromptHash(_ text: String) -> String {
        let input = Data((sessionSalt + "|" + text.trimmingCharacters(in: .whitespacesAndNewlines)).utf8)
        let digest = SHA256.hash(data: input)
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// Extracts only the enum case label (stripping all associated payloads such as URLs or prompts).
    nonisolated public static func safeEnumCaseName<T>(_ value: T) -> String {
        let mirror = Mirror(reflecting: value)
        if let label = mirror.children.first?.label {
            return label
        }
        let raw = String(describing: value)
        if let paren = raw.firstIndex(of: "(") {
            return String(raw[..<paren])
        }
        return raw
    }

    // MARK: - Context State

    public func setPrivateContext(_ isPrivate: Bool) {
        guard isEnabled else { return }
        if isPrivate && !isPrivateActive {
            // Structural Private Space guarantee: clear trailing context buffer & pending attempts on entry.
            ringBuffer.removeAll(keepingCapacity: true)
            activeAttemptID = nil
            navStartMsByTab.removeAll()
            askAttemptByMessageID.removeAll()
        }
        isPrivateActive = isPrivate
    }

    public func setAppActive(_ active: Bool) {
        guard isEnabled, isAppActive != active else { return }
        isAppActive = active
        emit(kind: .effect, name: active ? "app.active" : "app.inactive", isPrivate: isPrivateActive)
    }

    // MARK: - Attempt Correlation

    @discardableResult
    public func allocateAttemptID() -> Int {
        let id = nextAttemptID
        nextAttemptID += 1
        return id
    }

    @discardableResult
    public func withAttempt<R>(
        name: String,
        surface: FrictionSurface? = nil,
        tabID: UUID? = nil,
        spaceID: UUID? = nil,
        siteURL: URL? = nil,
        isPrivate: Bool? = nil,
        outcomeForResult: ((R) -> (ok: Bool, out: FrictionOutcome))? = nil,
        body: () -> R
    ) -> R {
        guard isEnabled else { return body() }
        let priv = isPrivate ?? isPrivateActive
        let parentID = activeAttemptID
        let aid = allocateAttemptID()
        let startMs = elapsedMs
        activeAttemptID = aid
        let result = body()
        activeAttemptID = parentID
        let durationMs = Int(max(0, elapsedMs - startMs))
        let evaluated = outcomeForResult?(result) ?? (true, .ok)
        emit(
            kind: .intent,
            name: name,
            aid: aid,
            pid: parentID,
            ok: evaluated.ok,
            out: evaluated.out,
            d: durationMs,
            sf: surface,
            tabID: tabID,
            spaceID: spaceID,
            siteURL: siteURL,
            isPrivate: priv
        )
        return result
    }

    // MARK: - High-Level Recording Helpers

    @discardableResult
    public func recordIntent(
        _ name: String,
        ok: Bool = true,
        out: FrictionOutcome? = nil,
        durationMs: Int? = nil,
        surface: FrictionSurface? = nil,
        tabID: UUID? = nil,
        spaceID: UUID? = nil,
        siteURL: URL? = nil,
        count: Int? = nil,
        parentAttemptID: Int? = nil,
        isPrivate: Bool? = nil
    ) -> Int? {
        guard isEnabled else { return nil }
        let aid = allocateAttemptID()
        emit(
            kind: .intent,
            name: name,
            aid: aid,
            pid: parentAttemptID ?? activeAttemptID,
            ok: ok,
            out: out ?? (ok ? .ok : .noop),
            d: durationMs,
            sf: surface,
            tabID: tabID,
            spaceID: spaceID,
            siteURL: siteURL,
            cnt: count,
            isPrivate: isPrivate ?? isPrivateActive
        )
        return aid
    }

    public func recordEffect(
        _ name: String,
        out: FrictionOutcome? = nil,
        durationMs: Int? = nil,
        surface: FrictionSurface? = nil,
        tabID: UUID? = nil,
        spaceID: UUID? = nil,
        siteURL: URL? = nil,
        engine: String? = nil,
        count: Int? = nil,
        hud: FrictionHUDCategory? = nil,
        attemptID: Int? = nil,
        isPrivate: Bool? = nil
    ) {
        guard isEnabled else { return }
        emit(
            kind: .effect,
            name: name,
            aid: attemptID ?? activeAttemptID,
            out: out,
            d: durationMs,
            sf: surface,
            tabID: tabID,
            spaceID: spaceID,
            siteURL: siteURL,
            eng: engine,
            cnt: count,
            hud: hud,
            isPrivate: isPrivate ?? isPrivateActive
        )
    }

    public func recordHUD(_ rawMessage: String, hasAction: Bool = false, surface: FrictionSurface? = nil) {
        guard isEnabled else { return }
        let category = FrictionHUDCategory.classify(rawMessage)
        recordEffect(
            hasAction ? "hud.action" : "hud.flash",
            out: category == .error || category == .unavailable ? .failed : .ok,
            surface: surface,
            hud: category
        )
    }

    public func recordNavigation(
        _ phase: FrictionNavPhase,
        tabID: UUID?,
        url: URL? = nil,
        engine: String? = nil,
        outcome: FrictionOutcome? = nil,
        isPrivate: Bool = false
    ) {
        guard isEnabled else { return }
        let effectivePrivate = isPrivate || isPrivateActive
        let tabOrd = tabOrdinal(tabID)
        let now = elapsedMs
        var duration: Int?
        var aid: Int? = activeAttemptID

        switch phase {
        case .start:
            let navAID = activeAttemptID ?? allocateAttemptID()
            aid = navAID
            if let tabOrd, !effectivePrivate {
                navStartMsByTab[tabOrd] = (now, navAID)
            }
        case .commit, .finish, .fail, .crash:
            if let tabOrd, let started = navStartMsByTab[tabOrd] {
                duration = Int(max(0, now - started.ms))
                aid = started.aid ?? aid
                if phase != .commit {
                    navStartMsByTab.removeValue(forKey: tabOrd)
                }
            }
        case .retry, .engineSwap:
            break
        }

        let resolvedOut: FrictionOutcome = outcome ?? {
            switch phase {
            case .fail: return .failed
            case .crash: return .crashed
            case .retry: return .retried
            case .engineSwap: return .fallback
            case .start, .commit, .finish: return .ok
            }
        }()

        emit(
            kind: phase == .start || phase == .retry ? .intent : .effect,
            name: "nav.\(phase.rawValue)",
            aid: aid,
            ok: resolvedOut == .ok,
            out: resolvedOut,
            d: duration,
            sf: .page,
            tabID: tabID,
            siteURL: url,
            eng: engine,
            isPrivate: effectivePrivate
        )
    }

    public func recordAsk(
        _ phase: FrictionAskPhase,
        messageID: UUID? = nil,
        promptText: String? = nil,
        provider: String? = nil,
        surface: FrictionSurface = .ask,
        outcome: FrictionOutcome? = nil,
        isPrivate: Bool? = nil
    ) {
        guard isEnabled else { return }
        let priv = isPrivate ?? isPrivateActive
        let now = elapsedMs
        var aid: Int?
        var pid: Int?
        var duration: Int?
        let promptLen = promptText?.trimmingCharacters(in: .whitespacesAndNewlines).count
        let promptHash = promptText.map { saltedPromptHash($0) }

        switch phase {
        case .submit:
            let newAID = allocateAttemptID()
            aid = newAID
            if let messageID, !priv {
                askAttemptByMessageID[messageID] = (newAID, now, false)
            }
        case .retry:
            let newAID = allocateAttemptID()
            aid = newAID
            if let messageID, let prev = askAttemptByMessageID[messageID] {
                pid = prev.aid
            }
            if let messageID, !priv {
                askAttemptByMessageID[messageID] = (newAID, now, false)
            }
        case .firstOutput:
            if let messageID, var tracked = askAttemptByMessageID[messageID] {
                guard !tracked.didFirstOutput else { return } // Emit first output strictly once per attempt.
                tracked.didFirstOutput = true
                askAttemptByMessageID[messageID] = tracked
                aid = tracked.aid
                duration = Int(max(0, now - tracked.submitMs))
            }
        case .complete, .stop, .error, .fallback, .toolError:
            if let messageID, let tracked = askAttemptByMessageID[messageID] {
                aid = tracked.aid
                duration = Int(max(0, now - tracked.submitMs))
                if phase == .complete || phase == .stop || phase == .error {
                    askAttemptByMessageID.removeValue(forKey: messageID)
                }
            }
        case .queue, .steer, .providerSwitch, .blocked:
            aid = allocateAttemptID()
            if let messageID, let tracked = askAttemptByMessageID[messageID] {
                pid = tracked.aid
            }
        }

        let resolvedOut: FrictionOutcome = outcome ?? {
            switch phase {
            case .error, .toolError: return .failed
            case .stop: return .stopped
            case .fallback: return .fallback
            case .retry: return .retried
            case .queue: return .queued
            case .steer: return .steered
            case .blocked: return .blocked
            default: return .ok
            }
        }()

        emit(
            kind: (phase == .submit || phase == .queue || phase == .steer || phase == .stop || phase == .retry || phase == .providerSwitch) ? .intent : .effect,
            name: "ask.\(phase.rawValue)",
            aid: aid,
            pid: pid,
            ok: resolvedOut == .ok || resolvedOut == .queued || resolvedOut == .steered,
            out: resolvedOut,
            d: duration,
            sf: surface,
            eng: provider,
            cnt: promptLen,
            hash: promptHash,
            isPrivate: priv
        )
    }

    public func recordHitch(durationMs: Int, surface: FrictionSurface? = nil) {
        guard isEnabled, isAppActive, durationMs >= 100 else { return }
        let now = elapsedMs
        // Only attribute hitches during active interaction (within 2 s of recent user activity).
        guard now - lastActivityTimestampMs <= 2000 else { return }
        let severity = durationMs >= 250 ? 2 : 1
        let linkedAID = (now - lastIntentTimestampMs <= 500) ? lastIntentAttemptID : nil
        emit(
            kind: .cost,
            name: "main.hitch",
            aid: linkedAID,
            ok: false,
            out: .timeout,
            d: durationMs,
            sf: surface,
            sev: severity,
            isPrivate: isPrivateActive
        )
    }

    public func recordDeadInput(kind name: String, surface: FrictionSurface? = nil, elapsedWaitMs: Int) {
        guard isEnabled else { return }
        emit(
            kind: .cost,
            name: name,
            ok: false,
            out: .noop,
            d: elapsedWaitMs,
            sf: surface,
            isPrivate: isPrivateActive
        )
    }

    /// Explicit "that felt bad" bookmark. Repeat within 2 s bumps severity `1 -> 2 -> 3`.
    @discardableResult
    public func markFriction(
        surface: FrictionSurface? = nil,
        engine: String? = nil,
        isLoading: Bool = false,
        askInFlight: Bool = false,
        isPrivate: Bool? = nil
    ) -> Int {
        guard isEnabled else { return 0 }
        let now = elapsedMs
        let severity: Int
        if now - lastMarkTimestampMs <= 2000 {
            severity = min(3, lastMarkSeverity + 1)
        } else {
            severity = 1
        }
        lastMarkTimestampMs = now
        lastMarkSeverity = severity

        let windowStart = now - 30_000
        let trailingCount = ringBuffer.filter { $0.t >= windowStart }.count
        let flags = (isLoading ? 1 : 0) | (askInFlight ? 2 : 0)
        emit(
            kind: .mark,
            name: "user.mark",
            aid: lastIntentAttemptID,
            ok: false,
            d: flags,
            sf: surface,
            eng: engine,
            sev: severity,
            cnt: trailingCount,
            isPrivate: isPrivate ?? isPrivateActive
        )
        flushSync()
        return severity
    }

    public func flushSync() {
        writer?.flushSync()
    }

    // MARK: - Core Emit + Privacy Gate

    private func emit(
        kind: FrictionKind,
        name: String,
        aid: Int? = nil,
        pid: Int? = nil,
        ok: Bool? = nil,
        out: FrictionOutcome? = nil,
        d: Int? = nil,
        sf: FrictionSurface? = nil,
        tabID: UUID? = nil,
        spaceID: UUID? = nil,
        siteURL: URL? = nil,
        eng: String? = nil,
        sev: Int? = nil,
        cnt: Int? = nil,
        hash: String? = nil,
        hud: FrictionHUDCategory? = nil,
        isPrivate: Bool
    ) {
        guard isEnabled, let writer else { return }

        // Privacy gate: drop Private Space events completely by default; if explicitly opted in via
        // `OHM_DEBUG_LOG_PRIVATE_STRUCTURAL=1`, emit structural-only (`p: 1`, zero identifying fields).
        if isPrivate && !logPrivateStructural {
            return
        }

        let now = elapsedMs
        if !didEmitHeader {
            didEmitHeader = true
            let iso = ISO8601DateFormatter().string(from: Date())
            seq += 1
            let header = FrictionRecord(
                t: now,
                seq: seq,
                k: .meta,
                n: "session.start",
                meta: [
                    "schema": "1",
                    "platform": platformName,
                    "session": sessionTag,
                    "wallISO": iso,
                    "privateStructural": logPrivateStructural ? "1" : "0",
                    "stripSites": stripSites ? "1" : "0"
                ]
            )
            writer.enqueue(header)
        }

        seq += 1
        let record: FrictionRecord
        if isPrivate {
            record = FrictionRecord(
                t: now,
                seq: seq,
                k: kind,
                n: name,
                aid: aid,
                pid: pid,
                ok: ok,
                out: out,
                d: d,
                sf: sf?.rawValue,
                tab: nil,
                sp: nil,
                site: nil,
                eng: nil,
                sev: sev,
                cnt: cnt,
                hash: nil,
                hud: nil,
                p: 1
            )
        } else {
            record = FrictionRecord(
                t: now,
                seq: seq,
                k: kind,
                n: name,
                aid: aid,
                pid: pid,
                ok: ok,
                out: out,
                d: d,
                sf: sf?.rawValue,
                tab: tabOrdinal(tabID),
                sp: spaceOrdinal(spaceID),
                site: safeSite(for: siteURL),
                eng: eng,
                sev: sev,
                cnt: cnt,
                hash: hash,
                hud: hud
            )
        }

        if kind == .intent {
            lastIntentTimestampMs = now
            lastIntentAttemptID = aid
            lastIntentName = name
            lastActivityTimestampMs = now
        } else if kind == .effect {
            lastActivityTimestampMs = now
        }

        if ringBuffer.count >= ringCapacity {
            ringBuffer.removeFirst()
        }
        ringBuffer.append(record)
        writer.enqueue(record)

        logger.debug("[\(kind.rawValue, privacy: .public)] \(name, privacy: .public) ok=\(ok ?? true) d=\(d ?? 0)ms")
    }
}

/// Observes `@Observable BrowserStore` via `withObservationTracking` and emits compact `.effect` diffs
/// without adding a single line of instrumentation inside `BrowserStore.swift`.
@MainActor
public final class DebugStoreProbe {
    private struct Snapshot: Equatable {
        let activeSpaceID: UUID?
        let isPrivate: Bool
        let activeTabID: UUID?
        let activeTabEngine: BrowserEngine?
        let activeTabHostURL: URL?
        let visibleTabIDs: Set<UUID>
        let splitSecondaryTabID: UUID?
        let isPeekOpen: Bool
        let isAskPanelOpen: Bool
        let isAskExpanded: Bool
        let showOnboardingSheet: Bool
        let showDoctorSheet: Bool
        let layoutMode: LayoutMode
        let actionCount: Int
        let undoneActionCount: Int
    }

    private weak var store: BrowserStore?
    private let recorder: DebugFrictionRecorder
    private var lastSnapshot: Snapshot?
    private var recentlyClosedTabIDs: Set<UUID> = []
    private var isStopped = false

    public init(store: BrowserStore, recorder: DebugFrictionRecorder = .shared) {
        self.store = store
        self.recorder = recorder
        guard recorder.isEnabled else { return }
        let initial = capture(store)
        lastSnapshot = initial
        recorder.setPrivateContext(initial.isPrivate)
        arm()
    }

    public func stop() {
        isStopped = true
    }

    private func capture(_ store: BrowserStore) -> Snapshot {
        let activeSpace = store.activeSpace
        let activeTab = store.activeTab
        var visibleIDs = Set<UUID>()
        visibleIDs.reserveCapacity(store.tabs.count)
        for tab in store.tabs where tab.archivedAt == nil {
            visibleIDs.insert(tab.id)
        }
        let undoneCount = store.actionTimeline.reduce(0) { $0 + ($1.isUndone ? 1 : 0) }
        return Snapshot(
            activeSpaceID: store.activeSpaceID,
            isPrivate: activeSpace?.kind == .private,
            activeTabID: activeTab?.id,
            activeTabEngine: activeTab?.engine,
            activeTabHostURL: activeTab?.url,
            visibleTabIDs: visibleIDs,
            splitSecondaryTabID: store.splitSessionBySpace[store.activeSpaceID]?.secondaryTabID,
            isPeekOpen: store.peekURL != nil,
            isAskPanelOpen: store.isAskPanelOpen,
            isAskExpanded: store.isAskExpanded,
            showOnboardingSheet: store.showOnboardingSheet,
            showDoctorSheet: store.showDoctorSheet,
            layoutMode: store.layoutMode,
            actionCount: store.actionTimeline.count,
            undoneActionCount: undoneCount
        )
    }

    private func arm() {
        guard !isStopped, let store else { return }
        withObservationTracking {
            _ = capture(store)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleChange()
            }
        }
    }

    private func handleChange() {
        guard !isStopped, let store else { return }
        let next = capture(store)
        defer {
            lastSnapshot = next
            arm()
        }
        guard let prev = lastSnapshot, prev != next else { return }

        if prev.isPrivate != next.isPrivate {
            recorder.setPrivateContext(next.isPrivate)
        }
        let surface: FrictionSurface = next.isAskPanelOpen ? .ask : .page

        if prev.activeSpaceID != next.activeSpaceID {
            recorder.recordEffect("store.spaceChanged", surface: surface, spaceID: next.activeSpaceID, isPrivate: next.isPrivate)
        }
        let added = next.visibleTabIDs.subtracting(prev.visibleTabIDs)
        let removed = prev.visibleTabIDs.subtracting(next.visibleTabIDs)
        if !removed.isEmpty {
            let target = removed.count == 1 ? removed.first : prev.activeTabID
            for id in removed {
                recentlyClosedTabIDs.insert(id)
            }
            if recentlyClosedTabIDs.count > 64 {
                recentlyClosedTabIDs = Set(recentlyClosedTabIDs.prefix(32))
            }
            recorder.recordEffect(
                "store.tabClosed",
                surface: surface,
                tabID: target,
                spaceID: prev.activeSpaceID,
                count: removed.count,
                isPrivate: prev.isPrivate || next.isPrivate
            )
        }
        if !added.isEmpty {
            let reopenedIDs = added.intersection(recentlyClosedTabIDs)
            recentlyClosedTabIDs.subtract(reopenedIDs)
            let reopened = !reopenedIDs.isEmpty
            let target = (reopened ? reopenedIDs.first : added.first) ?? next.activeTabID
            recorder.recordEffect(
                reopened ? "store.tabReopened" : "store.tabOpened",
                surface: surface,
                tabID: target,
                spaceID: next.activeSpaceID,
                siteURL: next.activeTabHostURL,
                count: added.count,
                isPrivate: next.isPrivate
            )
        }
        if prev.activeTabID != next.activeTabID {
            recorder.recordEffect(
                "store.tabSelected",
                surface: surface,
                tabID: next.activeTabID,
                spaceID: next.activeSpaceID,
                siteURL: next.activeTabHostURL,
                isPrivate: next.isPrivate
            )
        }
        if prev.activeTabEngine != next.activeTabEngine, let eng = next.activeTabEngine {
            recorder.recordEffect(
                "store.engineChanged",
                out: eng == .compatibility ? .fallback : .ok,
                surface: .page,
                tabID: next.activeTabID,
                spaceID: next.activeSpaceID,
                siteURL: next.activeTabHostURL,
                engine: eng == .compatibility ? "compat" : "webkit",
                isPrivate: next.isPrivate
            )
        }
        if prev.isPeekOpen != next.isPeekOpen {
            recorder.recordEffect(
                next.isPeekOpen ? "store.peekOpened" : "store.peekClosed",
                surface: .page,
                spaceID: next.activeSpaceID,
                isPrivate: next.isPrivate
            )
        }
        if prev.isAskPanelOpen != next.isAskPanelOpen {
            recorder.recordEffect(
                next.isAskPanelOpen ? "store.askOpened" : "store.askClosed",
                surface: next.isAskPanelOpen ? .ask : .page,
                spaceID: next.activeSpaceID,
                isPrivate: next.isPrivate
            )
        }
        if prev.isAskExpanded != next.isAskExpanded {
            recorder.recordEffect(
                next.isAskExpanded ? "store.askExpanded" : "store.askDocked",
                surface: .ask,
                spaceID: next.activeSpaceID,
                isPrivate: next.isPrivate
            )
        }
        if prev.showOnboardingSheet != next.showOnboardingSheet {
            recorder.recordEffect(
                next.showOnboardingSheet ? "store.onboardingOpened" : "store.onboardingClosed",
                surface: .sheet,
                isPrivate: next.isPrivate
            )
        }
        if prev.showDoctorSheet != next.showDoctorSheet {
            recorder.recordEffect(
                next.showDoctorSheet ? "store.doctorOpened" : "store.doctorClosed",
                surface: .sheet,
                isPrivate: next.isPrivate
            )
        }
        if prev.splitSecondaryTabID != next.splitSecondaryTabID {
            recorder.recordEffect(
                next.splitSecondaryTabID != nil ? "store.splitOpened" : "store.splitClosed",
                surface: .page,
                spaceID: next.activeSpaceID,
                isPrivate: next.isPrivate
            )
        }
        if prev.layoutMode != next.layoutMode {
            recorder.recordEffect(
                "store.layoutChanged",
                surface: .page,
                engine: next.layoutMode == .sidebar ? "sidebar" : "toolbar",
                isPrivate: next.isPrivate
            )
        }
        if next.undoneActionCount > prev.undoneActionCount {
            recorder.recordEffect(
                "store.actionUndone",
                surface: surface,
                spaceID: next.activeSpaceID,
                isPrivate: next.isPrivate
            )
        }
    }
}
#endif
