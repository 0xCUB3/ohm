import Observation
import WebKit

/// The content rules WebKit's binding compiles once for every page it builds:
/// Ohm's balanced protection, which a Space that blocks content applies.
@MainActor
@Observable
final class WebKitContentRules {
    // MARK: - Static Variables

    /// The longest the launch's pages wait for their first rules.
    private static let longestWait: Duration = .seconds(2)

    // MARK: - Variables

    /// Why the rules could not be compiled, when they could not.
    private(set) var errorDescription: String?
    /// The compiled rules, once compiled.
    @ObservationIgnored private(set) var balancedRuleLists: [WKContentRuleList]?
    /// What compiles the rules; nil compiles none.
    @ObservationIgnored var provider: (any BrowserContentRuleListProviding)?
    /// Incremented on invalidation so an older `prepare()` cannot overwrite
    /// rules compiled for a newer invalidation, and resident pages keep their
    /// current rules while a replacement compiles.
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var preparedGeneration: UInt64 = 0
    /// In-flight compilation shared by concurrent callers so only one runs at
    /// a time and a late failure cannot overwrite a newer success.
    @ObservationIgnored private var activePreparation: Task<UInt64?, Never>?

    /// Whether pages stopped waiting for the first rules, which could not be
    /// compiled or took too long. Nothing waits for them again.
    @ObservationIgnored private var stoppedWaiting = false
    /// The navigations waiting for the first rules.
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Timeout task bounding how long initial navigations wait.
    @ObservationIgnored private var waitTimeout: Task<Void, Never>?
    /// Whether this instance is observing `ContentRuleListsChanged`.
    @ObservationIgnored private var followsRuleLists = false

    /// Whether a page may load now: the rules are there, or are not worth
    /// waiting for.
    var isSettled: Bool { provider == nil || balancedRuleLists?.isEmpty == false || stoppedWaiting }

    // MARK: - Initializers

    init(provider: (any BrowserContentRuleListProviding)?) {
        self.provider = provider
    }

    // MARK: - Actions - Waiting

    /// Returns once a page may load: when the first rules are compiled, when
    /// they cannot be, or `limit` after the first page began to wait. Wakes on
    /// `ContentRuleListsChanged` (or `invalidate()`) instead of polling.
    func settle(within limit: Duration = longestWait) async {
        guard !isSettled else { return }
        if waiting.isEmpty {
            waitTimeout = Task { [weak self] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                self?.stopWaiting()
            }
            Task { await self.prepare() }
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Compiles each set the core announces as it comes, for as long as Ohm
    /// runs, so a new page has the latest rules whether or not a window is
    /// there to ask for them, or the first ones came after pages stopped
    /// waiting.
    private func followRuleLists() {
        guard !followsRuleLists, let provider = provider as? BrowserContentRuleListProvider else { return }
        followsRuleLists = true
        provider.observeRuleListsChange { [weak self] in
            guard let self else { return }
            self.followsRuleLists = false
            self.followRuleLists()
            guard (self.provider as? BrowserContentRuleListProvider)?.hasPublishedRuleLists == true else { return }
            self.invalidate()
            Task { await self.prepare() }
        }
    }

    private func stopWaiting() {
        guard !isSettled else { return }
        stoppedWaiting = true
        resumeWaiting()
    }

    private func resumeWaiting() {
        waitTimeout?.cancel()
        waitTimeout = nil
        let resumed = waiting
        waiting = []
        for navigation in resumed { navigation.resume() }
    }

    // MARK: - Actions - Compiling

    /// Compiles the rules unless the current generation is already prepared.
    func prepare() async {
        followRuleLists()
        while balancedRuleLists == nil || preparedGeneration != generation {
            let task: Task<UInt64?, Never>
            if let active = activePreparation {
                task = active
            } else {
                let created = Task { await self.compileCurrentGeneration() }
                activePreparation = created
                task = created
            }
            let failedGeneration = await task.value
            if activePreparation == task { activePreparation = nil }
            if failedGeneration == generation { return }
        }
    }

    private func compileCurrentGeneration() async -> UInt64? {
        guard let provider else {
            balancedRuleLists = []
            preparedGeneration = generation
            errorDescription = nil
            return nil
        }
        let target = generation
        do {
            let compiled = try await provider.balancedRuleLists()
            guard generation == target else { return nil }
            balancedRuleLists = compiled
            preparedGeneration = target
            errorDescription = nil
            if isSettled { resumeWaiting() }
            return nil
        } catch {
            guard generation == target else { return nil }
            errorDescription = error.localizedDescription
            stopWaiting()
            return target
        }
    }

    /// Marks the compiled rules stale so the next preparation compiles their
    /// replacement while resident pages keep the rules already in force.
    func invalidate() {
        generation &+= 1
        if !waiting.isEmpty, !isSettled {
            Task { await self.prepare() }
        }
    }

    /// The rules a Space with `policy` applies: none until they are compiled.
    func ruleLists(for policy: ContentBlockingPolicy) -> [WKContentRuleList] {
        policy.blocksContent ? balancedRuleLists ?? [] : []
    }
}
