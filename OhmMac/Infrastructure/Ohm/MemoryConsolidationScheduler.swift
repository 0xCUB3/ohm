import AppKit
import Foundation
import IOKit.ps
import OhmMemory

/// Has Ohm learn from the past day about once a day, while the Mac is idle and preferably plugged in: from the chats
/// of a person who chose to learn daily, and from what recurs in Context Awareness for one who turned that on.
@MainActor
final class MemoryConsolidationScheduler {
    // MARK: - Static Variables

    static let chatsKey = "OhmMemoryLastDailyChats"
    static let activityKey = "OhmMemoryLastActivityPass"
    static let foregroundBudget: Duration = MemoryDistiller.foregroundBudget
    private static let checkInterval: TimeInterval = 3_600
    private static let idleTime: TimeInterval = 300
    private static let activityWindow: TimeInterval = 14 * 86_400
    private static let maxSpaces = 3
    private static let maxSummaryTokens = 900

    // MARK: - Variables

    let distiller: MemoryDistiller
    private weak var application: BrowserMacApplication?
    private weak var memory: OhmLocalMemoryBackend?
    private let defaults: UserDefaults
    private let contextStore: ContextBlockStore
    private let watcherPreferences: @Sendable () -> ActivityWatcherPreferences
    private nonisolated(unsafe) let scheduler = NSBackgroundActivityScheduler(
        identifier: "app.ohm.browser.memory-consolidation")

    private static var isPluggedIn: Bool {
        guard let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return true }
        return IOPSGetProvidingPowerSourceType(sources)?.takeUnretainedValue() as String? == kIOPMACPowerKey
    }

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, memory: OhmLocalMemoryBackend, distiller: MemoryDistiller,
        defaults: UserDefaults = ExternalMemoryPreferences.sharedDefaults,
        contextStore: ContextBlockStore = .shared,
        watcherPreferences: @escaping @Sendable () -> ActivityWatcherPreferences = { .load() }
    ) {
        self.application = application
        self.memory = memory
        self.distiller = distiller
        self.defaults = defaults
        self.contextStore = contextStore
        self.watcherPreferences = watcherPreferences
    }

    deinit { scheduler.invalidate() }

    // MARK: - Actions

    func start() {
        guard !BrowserLaunchEnvironment.current.requiresIsolation else { return }
        scheduler.interval = Self.checkInterval
        scheduler.tolerance = Self.checkInterval / 2
        scheduler.repeats = true
        scheduler.qualityOfService = .background
        scheduler.schedule { [weak self] completion in
            Task { @MainActor in
                await self?.runIfDue()
                completion(.finished)
            }
        }
    }

    @discardableResult
    func runIfDue(now: Date = .now) async -> MemoryDistiller.ConsolidationResult? {
        guard let memory, OhmAIFeatures.shared.isEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled,
            // CoreGraphics means any input by a type with all bits set, which Swift doesn't import.
            let anyInput = CGEventType(rawValue: .max),
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) >= Self.idleTime
        else { return nil }
        let preferences = memory.learningPreferences
        let chatsSince =
            preferences.learnFromChats && preferences.cadence == .daily ? dueSince(Self.chatsKey, now: now) : nil
        let activityDue =
            preferences.learnFromActivity && preferences.cadence != .manualOnly && watches(at: now)
            && dueSince(Self.activityKey, now: now) != nil
        guard chatsSince != nil || activityDue else { return nil }
        return await runPass(
            preferences: preferences, chatsSince: chatsSince, includeActivity: activityDue, deadline: nil, now: now)
    }

    /// Foreground consolidation ("Dream now") bounded by `budget` (default 4 s), leaving unfinished work checkpointed.
    @discardableResult
    func consolidateNow(
        budget: Duration = MemoryConsolidationScheduler.foregroundBudget, now: Date = .now
    ) async -> MemoryDistiller.ConsolidationResult {
        guard let memory, OhmAIFeatures.shared.isEnabled else { return .init() }
        let preferences = memory.learningPreferences
        let chatsSince: Date? =
            preferences.learnFromChats && preferences.cadence != .manualOnly
            ? (defaults.object(forKey: Self.chatsKey) as? Date) ?? now.addingTimeInterval(-86_400)
            : nil
        let includeActivity = preferences.learnFromActivity && preferences.cadence != .manualOnly && watches(at: now)
        return await runPass(
            preferences: preferences, chatsSince: chatsSince, includeActivity: includeActivity,
            deadline: ContinuousClock.now + budget, now: now)
    }

    /// When the pass at `key` last ran, once it is due again, without advancing the timestamp before success.
    private func dueSince(_ key: String, now: Date) -> Date? {
        let last = defaults.object(forKey: key) as? Date
        let elapsed = last.map { max(0, Int(now.timeIntervalSince($0))) } ?? .max
        guard ConsolidationTiming().isDue(secondsSinceLast: elapsed, isPluggedIn: Self.isPluggedIn) else { return nil }
        return last ?? now.addingTimeInterval(-86_400)
    }

    private func runPass(
        preferences: MemoryLearningPreferences, chatsSince: Date?, includeActivity: Bool,
        deadline: ContinuousClock.Instant?, now: Date
    ) async -> MemoryDistiller.ConsolidationResult {
        let activities = includeActivity ? await collectActivityWork(preferences: preferences, now: now) : []
        let result = await distiller.consolidate(chatsSince: chatsSince, activities: activities, deadline: deadline)
        // Advance timestamps only after a non-blocked pass accounts for all eligible work (including valid empty replies).
        if chatsSince != nil && !result.wasBlocked && result.deferredTurns == 0 && !result.hasRemainingWork
            && !result.timedOut
        {
            defaults.set(now, forKey: Self.chatsKey)
            distiller.recordDailyChatsCompleted(at: now)
        }
        if includeActivity && !result.wasBlocked && result.deferredScopes == 0 && !result.timedOut {
            defaults.set(now, forKey: Self.activityKey)
        }
        return result
    }

    private func watches(at now: Date) -> Bool {
        let watcher = watcherPreferences()
        return watcher.isEnabled && watcher.pauseEnd(at: now) == nil
    }

    // MARK: - Actions - Activity

    /// Collects only changed open, unlocked activity scopes. Unchanged scopes are skipped with 0 scans and 0 tokens.
    private func collectActivityWork(
        preferences: MemoryLearningPreferences, now: Date
    ) async -> [MemoryDistiller.Activity] {
        guard let application, preferences.learnFromActivity, watches(at: now) else { return [] }
        let rawSince = now.addingTimeInterval(-Self.activityWindow).timeIntervalSince1970
        let since = Date(timeIntervalSince1970: floor(rawSince / 86_400) * 86_400)
        let dayBucket = Int64(floor(since.timeIntervalSince1970 / 86_400))
        let watcher = watcherPreferences()
        let exclusionFingerprint = ContextBlockStore.preferencesFingerprint(for: watcher)
        let generation = (try? await contextStore.activityGeneration()) ?? 0

        struct Candidate {
            let spaceID: UUID?
            let scopeKey: String
            let items: [ContextActivityDigest.Item]
            let fingerprint: String
        }

        var found: [Candidate] = []
        for spaceID in application.browser.spaceModels.map(\.id) + [nil] {
            guard spaceID == nil || openSpace(spaceID) != nil else { continue }
            let scopeKey = spaceID?.uuidString.lowercased() ?? "mac-wide"
            if distiller.shouldSkipActivityScope(
                scopeKey, generation: generation, exclusionFingerprint: exclusionFingerprint, dayBucket: dayBucket)
            {
                continue
            }
            let kept = await items(in: spaceID, preferences: preferences, since: since, watcher: watcher)
            let fingerprint = ContextActivityDigest.fingerprint(of: kept, salt: exclusionFingerprint)
            if kept.isEmpty
                || distiller.activityFingerprint(for: scopeKey, exclusionFingerprint: exclusionFingerprint)
                    == fingerprint
            {
                distiller.recordActivityCheckpoint(
                    scopeKey: scopeKey, generation: generation, exclusionFingerprint: exclusionFingerprint,
                    fingerprint: fingerprint, dayBucket: dayBucket, at: now)
                continue
            }
            found.append(Candidate(spaceID: spaceID, scopeKey: scopeKey, items: kept, fingerprint: fingerprint))
        }
        let spaces = found.filter { $0.spaceID != nil }.sorted {
            $0.items.reduce(0) { $0 + $1.dwellSeconds } > $1.items.reduce(0) { $0 + $1.dwellSeconds }
        }.prefix(Self.maxSpaces)
        return (Array(spaces) + found.filter { $0.spaceID == nil }).map { candidate in
            MemoryDistiller.Activity(
                spaceID: candidate.spaceID,
                summary: summary(of: candidate.items, in: candidate.spaceID, watcher: watcher),
                generation: generation, exclusionFingerprint: exclusionFingerprint, fingerprint: candidate.fingerprint,
                dayBucket: dayBucket
            ) { [weak self] in
                // Cleared, locked, paused, excluded, or mutated meanwhile: refuse to learn from stale data.
                guard let self, let memory = self.memory, memory.learningPreferences.learnFromActivity,
                    self.watches(at: .now), candidate.spaceID == nil || self.openSpace(candidate.spaceID) != nil
                else { return false }
                let currentExclusions = ContextBlockStore.preferencesFingerprint(for: self.watcherPreferences())
                guard currentExclusions == exclusionFingerprint else { return false }
                let currentGeneration = (try? await self.contextStore.activityGeneration()) ?? 0
                return currentGeneration == generation
            }
        }
    }

    /// What recurs in `spaceID`, without anything the person keeps out of Context Awareness now.
    private func items(
        in spaceID: UUID?, preferences: MemoryLearningPreferences, since: Date, watcher: ActivityWatcherPreferences
    ) async -> [ContextActivityDigest.Item] {
        guard spaceID == nil || openSpace(spaceID) != nil,
            let digest = try? await contextStore.activityDigest(
                context: MemoryAccessContext(spaceID: spaceID?.memorySpaceID, isPrivateSpace: false),
                preferences: preferences, since: since, maxTokens: Self.maxSummaryTokens)
        else { return [] }
        return Self.allowed(digest.items, by: watcher)
    }

    /// Titles and documents don't say which app or site they come from, so they go once any of those is kept out.
    static func allowed(
        _ items: [ContextActivityDigest.Item], by watcher: ActivityWatcherPreferences
    ) -> [ContextActivityDigest.Item] {
        let isExcluded = { (item: ContextActivityDigest.Item) in
            ActivityWatcherExclusion.isExcluded(
                bundleID: nil, appName: item.kind == .app ? item.value : nil,
                url: item.kind == .domain ? "https://\(item.value)" : nil,
                userExcludedBundleIDs: watcher.excludedApps, userExcludedDomains: watcher.excludedDomains)
        }
        let kept = items.filter { !isExcluded($0) }
        return kept.count == items.count ? kept : kept.filter { $0.kind == .app || $0.kind == .domain }
    }

    private func summary(
        of items: [ContextActivityDigest.Item], in spaceID: UUID?, watcher: ActivityWatcherPreferences
    ) -> String {
        var lines = items.map { item in
            "- \(item.kind.rawValue) \(item.value) (\(item.distinctDays) days, \(item.dwellSeconds / 60) min)"
        }
        if let space = openSpace(spaceID) {
            let sites = BrowsingRecall.frequentSites(in: space.groupHistory, excludedDomains: watcher.excludedDomains)
            if !sites.isEmpty { lines.append("Most visited: " + sites.map(\.host).joined(separator: ", ")) }
        }
        return lines.joined(separator: "\n")
    }

    private func openSpace(_ id: UUID?) -> SpaceModel? {
        guard let id, let application, !application.browser.isPrivateBrowsing,
            let space = application.browser.spaceModel(id), !application.spaceAccess.isLocked(space)
        else { return nil }
        return space
    }
}

/// When a daily pass is due: after 20 hours plugged in, and after a whole day however the Mac is powered.
struct ConsolidationTiming {
    // gdp: law Never more than once in 20 hours: secondsSinceLast < 72000 implies !result
    // gdp: law On battery it waits a whole day: (!isPluggedIn && secondsSinceLast < 86400) implies !result
    // gdp: law It is never put off past a day: secondsSinceLast >= 86400 implies result
    func isDue(secondsSinceLast: Int, isPluggedIn: Bool) -> Bool {
        return secondsSinceLast >= 86400 || (isPluggedIn && secondsSinceLast >= 72000)
    }
}
