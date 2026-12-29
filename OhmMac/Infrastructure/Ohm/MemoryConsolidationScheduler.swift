import AppKit
import Foundation
import IOKit.ps
import OhmMemory

/// Has Ohm learn from the past day about once a day, while the Mac is idle and preferably plugged in: from the chats
/// of a person who chose to learn daily, and from what recurs in Context Awareness for one who turned that on.
@MainActor
final class MemoryConsolidationScheduler {
    // MARK: - Static Variables

    private static let chatsKey = "OhmMemoryLastDailyChats"
    private static let activityKey = "OhmMemoryLastActivityPass"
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
    private nonisolated(unsafe) let scheduler = NSBackgroundActivityScheduler(
        identifier: "app.ohm.browser.memory-consolidation")

    private static var isPluggedIn: Bool {
        guard let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return true }
        return IOPSGetProvidingPowerSourceType(sources)?.takeUnretainedValue() as String? == kIOPMACPowerKey
    }

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, memory: OhmLocalMemoryBackend, distiller: MemoryDistiller,
        defaults: UserDefaults = ExternalMemoryPreferences.sharedDefaults
    ) {
        self.application = application
        self.memory = memory
        self.distiller = distiller
        self.defaults = defaults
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

    private func runIfDue(now: Date = .now) async {
        guard let memory, OhmAIFeatures.shared.isEnabled, !ProcessInfo.processInfo.isLowPowerModeEnabled,
            // CoreGraphics means any input by a type with all bits set, which Swift doesn't import.
            let anyInput = CGEventType(rawValue: .max),
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput) >= Self.idleTime
        else { return }
        let preferences = memory.learningPreferences
        if preferences.learnFromChats, preferences.cadence == .daily, let last = begin(Self.chatsKey, now: now) {
            distiller.distillChats(since: last)
        }
        if preferences.learnFromActivity, preferences.cadence != .manualOnly, Self.watches(at: now),
            begin(Self.activityKey, now: now) != nil
        {
            await consolidate(preferences, now: now)
        }
    }

    /// When the pass at `key` last ran, once it is due again, noting that it runs now. The first one only looks back
    /// a day.
    private func begin(_ key: String, now: Date) -> Date? {
        let last = defaults.object(forKey: key) as? Date
        let elapsed = last.map { max(0, Int(now.timeIntervalSince($0))) } ?? .max
        guard ConsolidationTiming().isDue(secondsSinceLast: elapsed, isPluggedIn: Self.isPluggedIn) else { return nil }
        defaults.set(now, forKey: key)
        return last ?? now.addingTimeInterval(-86_400)
    }

    private static func watches(at now: Date) -> Bool {
        let watcher = ActivityWatcherPreferences.load()
        return watcher.isEnabled && watcher.pauseEnd(at: now) == nil
    }

    // MARK: - Actions - Activity

    /// Each open Space learns from its own activity alone, and other apps, which belong to none, teach every Space.
    private func consolidate(_ preferences: MemoryLearningPreferences, now: Date) async {
        guard let application else { return }
        let since = now.addingTimeInterval(-Self.activityWindow)
        var found: [(spaceID: UUID?, items: [ContextActivityDigest.Item])] = []
        for spaceID in application.browser.spaceModels.map(\.id) + [nil] {
            let items = await items(in: spaceID, preferences: preferences, since: since)
            if !items.isEmpty { found.append((spaceID, items)) }
        }
        let spaces = found.filter { $0.spaceID != nil }.sorted {
            $0.items.reduce(0) { $0 + $1.dwellSeconds } > $1.items.reduce(0) { $0 + $1.dwellSeconds }
        }.prefix(Self.maxSpaces)
        for (spaceID, items) in Array(spaces) + found.filter({ $0.spaceID == nil }) {
            distiller.distill(
                MemoryDistiller.Activity(spaceID: spaceID, summary: summary(of: items, in: spaceID)) { [weak self] in
                    // Cleared, locked or turned off meanwhile, it teaches nothing.
                    guard let self, let memory = self.memory, Self.watches(at: .now) else { return false }
                    return await !self.items(in: spaceID, preferences: memory.learningPreferences, since: since)
                        .isEmpty
                })
        }
    }

    /// What recurs in `spaceID`, without anything the person keeps out of Context Awareness now.
    private func items(
        in spaceID: UUID?, preferences: MemoryLearningPreferences, since: Date
    ) async -> [ContextActivityDigest.Item] {
        guard spaceID == nil || openSpace(spaceID) != nil,
            let digest = try? await ContextBlockStore.shared.activityDigest(
                context: MemoryAccessContext(spaceID: spaceID?.memorySpaceID, isPrivateSpace: false),
                preferences: preferences, since: since, maxTokens: Self.maxSummaryTokens)
        else { return [] }
        return Self.allowed(digest.items, by: ActivityWatcherPreferences.load())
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

    private func summary(of items: [ContextActivityDigest.Item], in spaceID: UUID?) -> String {
        var lines = items.map { item in
            "- \(item.kind.rawValue) \(item.value) (\(item.distinctDays) days, \(item.dwellSeconds / 60) min)"
        }
        if let space = openSpace(spaceID) {
            let sites = BrowsingRecall.frequentSites(
                in: space.groupHistory, excludedDomains: ActivityWatcherPreferences.load().excludedDomains)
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
