import CryptoKit
import Darwin
import Dispatch
import Foundation
import OhmCore
import Synchronization

// MARK: - Types

/// When a pull request watch stops on its own.
public enum OhmPRWatchUntil: String, Sendable, Codable, Equatable {
    case checksAndReviews
    case merged
}

/// Concise structured event bullets emitted by `OhmPullRequestWatcher`.
public enum OhmPRWatchBullet: String, Sendable, Codable, Equatable {
    case checksFailed = "checks-failed"
    case checksPassed = "checks-passed"
    case reviewsUpdated = "reviews-updated"
    case conflicting = "conflicting"
    case merged = "merged"
    case exhausted = "exhausted"
}

/// Pull request lifecycle state decoded from GitHub CLI output.
public enum OhmPRState: String, Sendable, Codable, Equatable {
    case open = "OPEN"
    case closed = "CLOSED"
    case merged = "MERGED"
    case unknown = "UNKNOWN"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self).uppercased()
        self = OhmPRState(rawValue: raw) ?? .unknown
    }
}

/// Aggregate outcome across a pull request's status check rollup.
public enum OhmPRCheckOutcome: String, Sendable, Codable, Equatable {
    case none
    case pending
    case passed
    case failed
}

/// Persisted state for one watched pull request.
public struct OhmPRWatch: Sendable, Codable, Identifiable, Equatable {
    public let id: UUID
    public let threadID: UUID
    public let repository: String
    public let prNumber: Int
    public var until: OhmPRWatchUntil
    public var checksPending: Bool
    public var commentWakeCount: Int
    public var consecutiveFailures: Int
    public var lastFingerprint: String?
    public let startedAt: Date
    var lastState: OhmPRState?
    var lastMergeStateStatus: String?
    var lastCheckOutcome: OhmPRCheckOutcome?
    var lastFailedCheckSignature: String?
    var lastReviewSignature: String?
    var lastCommentSignature: String?

    public init(
        id: UUID = UUID(), threadID: UUID, repository: String, prNumber: Int,
        until: OhmPRWatchUntil = .checksAndReviews, checksPending: Bool = false,
        commentWakeCount: Int = 0, consecutiveFailures: Int = 0,
        lastFingerprint: String? = nil, startedAt: Date = Date()
    ) {
        self.id = id
        self.threadID = threadID
        self.repository = repository
        self.prNumber = prNumber
        self.until = until
        self.checksPending = checksPending
        self.commentWakeCount = commentWakeCount
        self.consecutiveFailures = consecutiveFailures
        self.lastFingerprint = lastFingerprint
        self.startedAt = startedAt
    }
}

/// Reactive wakeup payload delivered when a watched pull request meaningfully changes or stops.
public struct OhmPRWatchEvent: Sendable, Equatable {
    public let watch: OhmPRWatch
    public let bullets: [OhmPRWatchBullet]
    public let summary: String
    public let stopped: Bool
}

public struct OhmPRAuthor: Sendable, Codable, Equatable {
    public let login: String?
    public init(login: String? = nil) { self.login = login }
}

public struct OhmPRCheckRun: Sendable, Codable, Equatable {
    public let typename: String?
    public let name: String?
    public let context: String?
    public let status: String?
    public let conclusion: String?
    public let state: String?
    public let detailsURL: String?
    public let targetURL: String?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case name, context, status, conclusion, state
        case detailsURL = "detailsUrl"
        case targetURL = "targetUrl"
    }

    public var displayName: String { name ?? context ?? "check" }

    public var isPending: Bool {
        let s = status?.uppercased() ?? ""
        let st = state?.uppercased() ?? ""
        return ["QUEUED", "IN_PROGRESS", "PENDING", "WAITING", "REQUESTED"].contains(s) || st == "PENDING"
            || st == "EXPECTED"
    }

    public var isFailure: Bool {
        let c = conclusion?.uppercased() ?? ""
        let st = state?.uppercased() ?? ""
        return ["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"].contains(c)
            || st == "FAILURE" || st == "ERROR"
    }

    public init(
        typename: String? = nil, name: String? = nil, context: String? = nil, status: String? = nil,
        conclusion: String? = nil, state: String? = nil, detailsURL: String? = nil, targetURL: String? = nil
    ) {
        self.typename = typename
        self.name = name
        self.context = context
        self.status = status
        self.conclusion = conclusion
        self.state = state
        self.detailsURL = detailsURL
        self.targetURL = targetURL
    }
}

public struct OhmPRReview: Sendable, Codable, Equatable {
    public let id: String?
    public let author: OhmPRAuthor?
    public let state: String?
    public let body: String?
    public let submittedAt: String?

    public init(
        id: String? = nil, author: OhmPRAuthor? = nil, state: String? = nil, body: String? = nil,
        submittedAt: String? = nil
    ) {
        self.id = id
        self.author = author
        self.state = state
        self.body = body
        self.submittedAt = submittedAt
    }
}

public struct OhmPRComment: Sendable, Codable, Equatable {
    public let id: String?
    public let author: OhmPRAuthor?
    public let body: String?
    public let createdAt: String?
    public let updatedAt: String?

    public init(
        id: String? = nil, author: OhmPRAuthor? = nil, body: String? = nil, createdAt: String? = nil,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var normalizedAuthor: String {
        let raw = author?.login?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return raw.hasSuffix("[bot]") ? String(raw.dropLast(5)) : raw
    }

    var isNoisyBotComment: Bool {
        let lower = (body ?? "").lowercased()
        if normalizedAuthor == "chatgpt-codex-connector" {
            return ["codex:running", "review in progress", "is reviewing", "starting review", "will post a review"]
                .contains { lower.contains($0) }
        }
        if normalizedAuthor == "coderabbitai" {
            return ["currently processing", "reviewing files", "review in progress"].contains { lower.contains($0) }
        }
        return false
    }

    var isCodeRabbitPreMergeDigest: Bool {
        guard normalizedAuthor == "coderabbitai" else { return false }
        let lower = (body ?? "").lowercased()
        return lower.contains("pre-merge checks") || lower.contains("pre_merge_checks")
            || lower.contains("auto-generated comment: summarize by coderabbitai")
    }

    var stableSignatureComponent: String {
        let rawBody = body ?? ""
        if isCodeRabbitPreMergeDigest {
            let stripped =
                rawBody
                .replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: " ", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return "coderabbit-pre-merge|\(normalizedAuthor)|\(OhmPullRequestWatcher.sha256Hex(stripped))"
        }
        return "comment|\(id ?? "")|\(normalizedAuthor)|\(OhmPullRequestWatcher.sha256Hex(rawBody))"
    }
}

/// Snapshot returned by `gh pr view --json state,mergeStateStatus,statusCheckRollup,reviews,comments`.
public struct OhmPRSnapshot: Sendable, Codable, Equatable {
    public let state: OhmPRState
    public let mergeStateStatus: String?
    public let statusCheckRollup: [OhmPRCheckRun]
    public let reviews: [OhmPRReview]
    public let comments: [OhmPRComment]

    enum CodingKeys: String, CodingKey {
        case state, mergeStateStatus, statusCheckRollup, reviews, comments
    }

    public init(
        state: OhmPRState, mergeStateStatus: String? = nil, statusCheckRollup: [OhmPRCheckRun] = [],
        reviews: [OhmPRReview] = [], comments: [OhmPRComment] = []
    ) {
        self.state = state
        self.mergeStateStatus = mergeStateStatus
        self.statusCheckRollup = statusCheckRollup
        self.reviews = reviews
        self.comments = comments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(OhmPRState.self, forKey: .state)
        mergeStateStatus = try c.decodeIfPresent(String.self, forKey: .mergeStateStatus)
        statusCheckRollup = try c.decodeIfPresent([OhmPRCheckRun].self, forKey: .statusCheckRollup) ?? []
        reviews = try c.decodeIfPresent([OhmPRReview].self, forKey: .reviews) ?? []
        comments = try c.decodeIfPresent([OhmPRComment].self, forKey: .comments) ?? []
    }

    public var checkOutcome: OhmPRCheckOutcome {
        guard !statusCheckRollup.isEmpty else { return .none }
        if statusCheckRollup.contains(where: \.isFailure) { return .failed }
        return statusCheckRollup.contains(where: \.isPending) ? .pending : .passed
    }

    public var checksPending: Bool { statusCheckRollup.contains(where: \.isPending) }

    public var isConflicting: Bool {
        let normalized = mergeStateStatus?.uppercased() ?? ""
        return normalized == "DIRTY" || normalized == "CONFLICTING"
    }

    var reviewSignature: String {
        let entries = reviews.map {
            "\($0.id ?? "")|\($0.author?.login?.lowercased() ?? "")|\($0.state?.uppercased() ?? "")|\(OhmPullRequestWatcher.sha256Hex($0.body ?? ""))"
        }.sorted()
        return OhmPullRequestWatcher.sha256Hex(entries.joined(separator: "\n"))
    }

    var commentSignature: String {
        let relevant = Set(comments.filter { !$0.isNoisyBotComment }.map(\.stableSignatureComponent))
        return OhmPullRequestWatcher.sha256Hex(relevant.sorted().joined(separator: "\n"))
    }

    var failedCheckSignature: String {
        let failed = statusCheckRollup.filter(\.isFailure).map {
            "\($0.displayName)|\($0.status?.uppercased() ?? "")|\($0.state?.uppercased() ?? "")|\($0.conclusion?.uppercased() ?? "")"
        }.sorted()
        return OhmPullRequestWatcher.sha256Hex(failed.joined(separator: "\n"))
    }

    /// Deterministic hash over actionable PR state, excluding noisy bot progress comments.
    public var fingerprint: String {
        let checkLines = statusCheckRollup.map {
            "\($0.displayName)|\($0.status?.uppercased() ?? $0.state?.uppercased() ?? "")|\($0.conclusion?.uppercased() ?? "")"
        }.sorted().joined(separator: "\n")
        return OhmPullRequestWatcher.sha256Hex(
            [
                "state=\(state.rawValue)", "merge=\(mergeStateStatus?.uppercased() ?? "")", "checks=\(checkLines)",
                "failed=\(failedCheckSignature)", "reviews=\(reviewSignature)", "comments=\(commentSignature)",
            ].joined(separator: "\n--\n")
        )
    }
}

// MARK: - Watcher

/// Coalesced PR watcher with zero wakeups when empty and atomic `0600` persistence when non-empty.
///
/// Mirrors T3 Code's `PullRequestWatchReactor`: polls at 30s while checks are pending and 120s
/// otherwise, suppresses bot progress noise, and stops after 10 comment-only wakes or 8 failures.
public final class OhmPullRequestWatcher: Sendable {
    // MARK: - Types

    public typealias SnapshotRunner = @Sendable (_ repository: String, _ prNumber: Int) async throws -> OhmPRSnapshot

    public enum WatchError: Error, Sendable, Equatable {
        case ghUnavailable
        case commandFailed(status: Int32, stderr: String)
        case timedOut
    }

    private struct State {
        var loaded = false
        var watches: [UUID: OhmPRWatch] = [:]
        var timer: DispatchSourceTimer?
        var armedInterval: TimeInterval?
        var polling = false
        var pendingRepoll = false
        var onChange: (@Sendable () -> Void)?
    }

    // MARK: - Static Variables

    public static let defaultStoreURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Ohm/Ask/pr-watches.json")
    public static let pendingPollInterval: TimeInterval = 30
    public static let idlePollInterval: TimeInterval = 120
    public static let maxCommentOnlyWakes = 10
    public static let maxConsecutiveFailures = 8
    private static let commandTimeoutSeconds: TimeInterval = 20

    // MARK: - Variables

    public let storeURL: URL
    private let now: @Sendable () -> Date
    private let runner: SnapshotRunner
    private let onEvent: @Sendable (OhmPRWatchEvent) -> Void
    private let timerQueue = DispatchQueue(label: "app.ohm.agent.pr-watcher", qos: .utility)
    private let state = Mutex<State>(State())

    public var hasArmedTimer: Bool { state.withLock { $0.timer != nil } }
    public var armedInterval: TimeInterval? { state.withLock { $0.armedInterval } }
    public var activeWatchCount: Int { state.withLock { $0.watches.count } }

    // MARK: - Initializers

    public init(
        storeURL: URL = OhmPullRequestWatcher.defaultStoreURL,
        now: @escaping @Sendable () -> Date = Date.init,
        runner: @escaping SnapshotRunner = OhmPullRequestWatcher.runGHPRView,
        onEvent: @escaping @Sendable (OhmPRWatchEvent) -> Void
    ) {
        self.storeURL = storeURL
        self.now = now
        self.runner = runner
        self.onEvent = onEvent
    }

    deinit { stop() }

    // MARK: - Actions - Watching

    /// Installs what to call after the watched set changes. It runs on whichever thread changed it.
    public func setChangeHandler(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onChange = handler }
    }

    private func notifyChange() {
        let handler = state.withLock { $0.onChange }
        handler?()
    }

    public func loadIfNeeded() {
        let hasWatches = state.withLock { current in
            guard !current.loaded else { return false }
            loadLocked(&current)
            reconcileTimerLocked(&current)
            return !current.watches.isEmpty
        }
        if hasWatches { notifyChange() }
    }

    public func watches(forThread threadID: UUID? = nil) -> [OhmPRWatch] {
        state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            return current.watches.values.filter { threadID == nil || $0.threadID == threadID }.sorted {
                $0.startedAt != $1.startedAt ? $0.startedAt < $1.startedAt : $0.id.uuidString < $1.id.uuidString
            }
        }
    }

    @discardableResult
    public func watch(
        id: UUID = UUID(), threadID: UUID, repository: String, prNumber: Int,
        until: OhmPRWatchUntil = .checksAndReviews, prime: Bool = true
    ) -> OhmPRWatch {
        let watch = state.withLock { current -> OhmPRWatch in
            if !current.loaded { loadLocked(&current) }
            if var existing = current.watches.values.first(where: {
                $0.threadID == threadID && $0.repository == repository && $0.prNumber == prNumber
            }) {
                existing.until = until
                current.watches[existing.id] = existing
                persistLocked(current.watches)
                reconcileTimerLocked(&current)
                return existing
            }
            let watch = OhmPRWatch(
                id: id, threadID: threadID, repository: repository, prNumber: prNumber, until: until, startedAt: now())
            current.watches[watch.id] = watch
            persistLocked(current.watches)
            reconcileTimerLocked(&current)
            return watch
        }
        notifyChange()
        if prime {
            Task { [weak self] in await self?.pollNow() }
        }
        return watch
    }

    @discardableResult
    public func unwatch(id: UUID) -> Bool {
        let removed = state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            guard current.watches.removeValue(forKey: id) != nil else { return false }
            persistLocked(current.watches)
            reconcileTimerLocked(&current)
            return true
        }
        if removed { notifyChange() }
        return removed
    }

    @discardableResult
    public func unwatchAll(forThread threadID: UUID) -> Int {
        let count = state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            let ids = current.watches.values.compactMap { $0.threadID == threadID ? $0.id : nil }
            guard !ids.isEmpty else { return 0 }
            for id in ids { current.watches.removeValue(forKey: id) }
            persistLocked(current.watches)
            reconcileTimerLocked(&current)
            return ids.count
        }
        if count > 0 { notifyChange() }
        return count
    }

    public func stop() {
        let timer = state.withLock { current -> DispatchSourceTimer? in
            defer {
                current.timer = nil
                current.armedInterval = nil
            }
            return current.timer
        }
        timer?.cancel()
    }

    public func pollNow() async {
        let shouldStart: Bool = state.withLock { current in
            if !current.loaded { loadLocked(&current) }
            guard !current.watches.isEmpty else { return false }
            if current.polling {
                current.pendingRepoll = true
                return false
            }
            current.polling = true
            return true
        }
        guard shouldStart else { return }

        let maxConcurrent = 4
        while true {
            let batch: [OhmPRWatch] = state.withLock { current in
                current.pendingRepoll = false
                return Array(current.watches.values)
            }
            var events: [OhmPRWatchEvent] = []
            if !batch.isEmpty {
                let runner = self.runner
                let results = await withTaskGroup(
                    of: (UUID, Result<OhmPRSnapshot, Error>).self,
                    returning: [(UUID, Result<OhmPRSnapshot, Error>)].self
                ) { group in
                    var iterator = batch.makeIterator()
                    func enqueueNext() -> Bool {
                        guard let next = iterator.next() else { return false }
                        group.addTask {
                            do { return (next.id, .success(try await runner(next.repository, next.prNumber))) } catch {
                                return (next.id, .failure(error))
                            }
                        }
                        return true
                    }
                    for _ in 0..<min(maxConcurrent, batch.count) where enqueueNext() {}
                    var collected: [(UUID, Result<OhmPRSnapshot, Error>)] = []
                    collected.reserveCapacity(batch.count)
                    for await pair in group {
                        collected.append(pair)
                        _ = enqueueNext()
                    }
                    return collected
                }
                events = state.withLock { current in
                    var emitted: [OhmPRWatchEvent] = []
                    for (watchID, result) in results {
                        guard let latest = current.watches[watchID] else { continue }
                        let outcome =
                            switch result {
                            case .success(let snapshot): Self.evaluateSnapshot(snapshot, for: latest)
                            case .failure(let error): Self.evaluateFailure(error, for: latest)
                            }
                        if outcome.shouldRemove {
                            current.watches.removeValue(forKey: watchID)
                        } else {
                            current.watches[watchID] = outcome.updated
                        }
                        if let event = outcome.event { emitted.append(event) }
                    }
                    persistLocked(current.watches)
                    reconcileTimerLocked(&current)
                    return emitted
                }
            }
            for event in events { onEvent(event) }
            // After the event, so the chat is already woken when it no longer waits.
            if events.contains(where: \.stopped) { notifyChange() }

            let runAgain: Bool = state.withLock { current in
                if current.pendingRepoll && !current.watches.isEmpty {
                    current.pendingRepoll = false
                    return true
                }
                current.pendingRepoll = false
                current.polling = false
                return false
            }
            if !runAgain { break }
        }
    }

    // MARK: - Actions - Diffing & Noise Suppression

    private static func evaluateSnapshot(
        _ snapshot: OhmPRSnapshot, for watch: OhmPRWatch
    ) -> (updated: OhmPRWatch, event: OhmPRWatchEvent?, shouldRemove: Bool) {
        var next = watch
        next.consecutiveFailures = 0
        next.checksPending = snapshot.checksPending
        let previousFingerprint = watch.lastFingerprint
        next.lastFingerprint = snapshot.fingerprint
        next.lastState = snapshot.state
        next.lastMergeStateStatus = snapshot.mergeStateStatus?.uppercased()
        next.lastCheckOutcome = snapshot.checkOutcome
        next.lastFailedCheckSignature = snapshot.failedCheckSignature
        next.lastReviewSignature = snapshot.reviewSignature
        next.lastCommentSignature = snapshot.commentSignature

        if snapshot.state == .merged {
            return (
                next,
                OhmPRWatchEvent(
                    watch: next, bullets: [.merged], summary: "PR #\(watch.prNumber) merged.", stopped: true), true
            )
        }
        if snapshot.state == .closed {
            return (
                next,
                OhmPRWatchEvent(
                    watch: next, bullets: [.exhausted], summary: "PR #\(watch.prNumber) closed without merging.",
                    stopped: true), true
            )
        }
        if previousFingerprint == nil {
            guard watch.until == .checksAndReviews,
                !snapshot.checksPending || snapshot.checkOutcome == .failed
            else { return (next, nil, false) }
            var bullets: [OhmPRWatchBullet] = []
            var notes: [String] = []
            if snapshot.checkOutcome == .failed {
                bullets.append(.checksFailed)
                notes.append("checks failed")
            } else if snapshot.checkOutcome == .passed {
                bullets.append(.checksPassed)
                notes.append("checks passed")
            }
            if snapshot.isConflicting {
                bullets.append(.conflicting)
                notes.append("merge conflicts detected")
            }
            if !snapshot.reviews.isEmpty {
                bullets.append(.reviewsUpdated)
                notes.append("reviews updated")
            }
            guard !bullets.isEmpty else { return (next, nil, false) }
            let summary = "PR #\(watch.prNumber): \(notes.joined(separator: ", "))."
            return (next, OhmPRWatchEvent(watch: next, bullets: bullets, summary: summary, stopped: false), false)
        }
        guard next.lastFingerprint != previousFingerprint else { return (next, nil, false) }

        var bullets: [OhmPRWatchBullet] = []
        var notes: [String] = []
        let failedChanged =
            snapshot.checkOutcome == .failed
            && (watch.lastCheckOutcome != .failed
                || snapshot.failedCheckSignature != watch.lastFailedCheckSignature
                || (watch.checksPending && !snapshot.checksPending))
        if failedChanged {
            bullets.append(.checksFailed)
            notes.append(
                watch.lastCheckOutcome == .failed && watch.checksPending && !snapshot.checksPending
                    ? "checks finished with failures"
                    : "checks failed")
        } else if snapshot.checkOutcome == .passed, watch.lastCheckOutcome != .passed {
            bullets.append(.checksPassed)
            notes.append("checks passed")
        }
        let wasConflicting = watch.lastMergeStateStatus == "DIRTY" || watch.lastMergeStateStatus == "CONFLICTING"
        if snapshot.isConflicting && !wasConflicting {
            bullets.append(.conflicting)
            notes.append("merge conflicts detected")
        }
        let reviewChanged = snapshot.reviewSignature != watch.lastReviewSignature
        let commentChanged = snapshot.commentSignature != watch.lastCommentSignature
        if reviewChanged || commentChanged {
            bullets.append(.reviewsUpdated)
            notes.append(reviewChanged ? "reviews updated" : "new comments posted")
        }
        guard !bullets.isEmpty else { return (next, nil, false) }

        if bullets == [.reviewsUpdated] && !reviewChanged && commentChanged {
            next.commentWakeCount += 1
            if next.commentWakeCount >= maxCommentOnlyWakes {
                let summary = "Stopped watching PR #\(watch.prNumber) after \(maxCommentOnlyWakes) comment-only wakes."
                return (
                    next, OhmPRWatchEvent(watch: next, bullets: [.exhausted], summary: summary, stopped: true), true
                )
            }
        } else {
            next.commentWakeCount = 0
        }
        let summary = "PR #\(watch.prNumber): \(notes.joined(separator: ", "))."
        return (next, OhmPRWatchEvent(watch: next, bullets: bullets, summary: summary, stopped: false), false)
    }

    private static func evaluateFailure(_ error: Error, for watch: OhmPRWatch) -> (
        updated: OhmPRWatch, event: OhmPRWatchEvent?, shouldRemove: Bool
    ) {
        var next = watch
        if case WatchError.ghUnavailable = error {
            let summary = "Install GitHub CLI (brew install gh) and run gh auth login to watch pull requests."
            return (next, OhmPRWatchEvent(watch: next, bullets: [.exhausted], summary: summary, stopped: true), true)
        }
        if case WatchError.commandFailed(_, let stderr) = error, isAuthFailure(stderr) {
            let summary =
                "Stopped watching PR #\(watch.prNumber): GitHub CLI isn't signed in or lacks access. Run gh auth login in Terminal and try again."
            return (next, OhmPRWatchEvent(watch: next, bullets: [.exhausted], summary: summary, stopped: true), true)
        }
        next.consecutiveFailures += 1
        guard next.consecutiveFailures >= maxConsecutiveFailures else { return (next, nil, false) }
        let summary =
            "Stopped watching PR #\(watch.prNumber) after \(maxConsecutiveFailures) consecutive read failures."
        return (next, OhmPRWatchEvent(watch: next, bullets: [.exhausted], summary: summary, stopped: true), true)
    }

    private static func isAuthFailure(_ stderr: String) -> Bool {
        stderr.range(
            of: #"not logged into|gh auth login|bad credentials|\b(401|403)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    // MARK: - Actions - Timer & Persistence

    private func reconcileTimerLocked(_ current: inout State) {
        guard !current.watches.isEmpty else {
            current.timer?.cancel()
            current.timer = nil
            current.armedInterval = nil
            return
        }
        let interval =
            current.watches.values.contains(where: \.checksPending) ? Self.pendingPollInterval : Self.idlePollInterval
        if current.timer != nil, current.armedInterval == interval { return }
        current.timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            Task { await self.pollNow() }
        }
        current.timer = timer
        current.armedInterval = interval
        timer.resume()
    }

    private func loadLocked(_ current: inout State) {
        current.loaded = true
        guard let data = try? Data(contentsOf: storeURL),
            let decoded = try? Self.makeDecoder().decode([OhmPRWatch].self, from: data)
        else { return }
        for watch in decoded { current.watches[watch.id] = watch }
    }

    private func persistLocked(_ watches: [UUID: OhmPRWatch]) {
        let fm = FileManager.default
        if watches.isEmpty {
            if fm.fileExists(atPath: storeURL.path) { try? fm.removeItem(at: storeURL) }
            return
        }
        let dir = storeURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            _ = Darwin.chmod(dir.path, 0o700)
        }
        let sorted = watches.values.sorted { $0.id.uuidString < $1.id.uuidString }
        guard let data = try? Self.makeEncoder().encode(sorted) else { return }
        try? PrivateFile.replace(storeURL, with: data)
    }

    // MARK: - Actions - GitHub CLI Runner

    private static let maxSnapshotBytes = 4 * 1024 * 1024

    public static func runGHPRView(repository: String, prNumber: Int) async throws -> OhmPRSnapshot {
        guard let ghURL = resolveGHExecutable() else { throw WatchError.ghUnavailable }
        let res = await SubprocessLifecycle.runCaptured(
            executable: ghURL.path,
            arguments: [
                "pr", "view", String(prNumber), "--repo", repository,
                "--json", "state,mergeStateStatus,statusCheckRollup,reviews,comments",
            ],
            timeoutSeconds: commandTimeoutSeconds,
            maxOutputBytes: maxSnapshotBytes)
        if res.timedOut { throw WatchError.timedOut }
        if let err = res.spawnError { throw WatchError.commandFailed(status: -1, stderr: err) }
        if res.exitCode != 0 {
            throw WatchError.commandFailed(
                status: res.exitCode,
                stderr: res.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try JSONDecoder().decode(OhmPRSnapshot.self, from: res.stdout)
    }

    private static func resolveGHExecutable() -> URL? {
        let fm = FileManager.default
        for path in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"] where fm.isExecutableFile(atPath: path)
        {
            return URL(fileURLWithPath: path)
        }
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let candidate = "\(dir)/gh"
            if fm.isExecutableFile(atPath: candidate) { return URL(fileURLWithPath: candidate) }
        }
        return nil
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
