import Dispatch
import Foundation
import WebKit

/// Compiles the core's content rule lists into a WebKit rule-list store and
/// hands out the compiled lists. A list the store already holds under its
/// identifier is never compiled again, so a launch compiles only what changed,
/// and the lists Ohm compiled that no set names any more are removed. The
/// set before the current one stays compiled for the rest of the launch: the
/// store compiles on the main thread, parsing a whole set first, and a switch
/// back, as between Balanced and Strict, then only looks its lists up.
@MainActor
final class BrowserContentRuleListProvider: BrowserContentRuleListProviding {
    // MARK: - Static Variables

    /// The identifiers of the lists Ohm compiles, current and past, which
    /// tell its own lists apart from another client's in a shared store.
    private static let ownedPrefixes = [
        "app.ohm.browser.content-filter.", "com.pauldavis.ohm.content-filter.",
        "com.pauldavis.ohm.content-blocking.",
    ]
    /// How an isolated launch names its store in the temporary folder, its
    /// process identifier following.
    nonisolated private static let isolatedStorePrefix = "OhmIsolatedContentRules-"
    /// This process's isolated store, which goes when the process exits.
    nonisolated(unsafe) private static var isolatedStore: URL?
    private static let liveProviders = NSHashTable<BrowserContentRuleListProvider>.weakObjects()
    private static var pressureSource: (any DispatchSourceMemoryPressure)?

    // MARK: - Variables

    private let core: OhmKernel
    private let ruleListStore: WKContentRuleListStore?
    private let compiler = BrowserContentRuleListCompilerAdapter()
    private var cached: (set: ContentRuleListSet, lists: [WKContentRuleList])?
    /// The set compiled before the cached one this launch, whose lists stay
    /// in the store.
    private var previous: ContentRuleListSet?
    /// Identifiers of sets currently compiling, so a concurrent cleanup never
    /// removes a list another compilation is about to use.
    private var inFlightSets: [UUID: [String]] = [:]
    /// Background cleanup task sweeping stale compiled lists after returning.
    private(set) var staleCleanupTask: Task<Void, Never>?

    /// Whether the core has published a non-empty rule-list set.
    var hasPublishedRuleLists: Bool {
        core.state.contentRuleLists?.identifiers.isEmpty == false
    }

    // MARK: - Initializers

    init(core: OhmKernel, ruleListStore: WKContentRuleListStore? = .default()) {
        self.core = core
        self.ruleListStore = ruleListStore
        Self.liveProviders.add(self)
        Self.startPressureMonitorIfNeeded()
    }

    private static func startPressureMonitorIfNeeded() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                guard let source = Self.pressureSource,
                    source.data.contains(.warning) || source.data.contains(.critical)
                else { return }
                Self.relieveMemoryPressure()
            }
        }
        pressureSource = source
        source.resume()
    }

    /// Drops retained fallback rule sets on warning or critical memory pressure.
    static func relieveMemoryPressure() {
        for provider in liveProviders.allObjects {
            provider.previous = nil
        }
    }

    /// The provider a launch uses: an isolated launch compiles into a store of
    /// its own, which no other profile reads.
    static func forLaunch(
        core: OhmKernel,
        launchEnvironment: BrowserLaunchEnvironment = .current
    ) -> BrowserContentRuleListProvider {
        guard launchEnvironment.requiresIsolation else { return BrowserContentRuleListProvider(core: core) }
        // A named isolated profile keeps its store between launches, as the
        // installed app does; any other's goes with its launch.
        let folder =
            launchEnvironment.persistentIsolationID.map(namedIsolatedStore) ?? isolatedStore ?? makeIsolatedStore()
        return BrowserContentRuleListProvider(core: core, ruleListStore: WKContentRuleListStore(url: folder))
    }

    // MARK: - Actions - Compiling

    func balancedRuleLists() async throws -> [WKContentRuleList] {
        guard let ruleListStore else { return [] }
        while true {
            let set: ContentRuleListSet
            if let published = core.state.contentRuleLists {
                set = published
            } else {
                // The core starts converting on the first ask and announces the
                // rules once they are ready; until then it answers what it has.
                guard let answered = try? core.query(ContentRuleLists()) else { return [] }
                if core.state.contentRuleLists == nil { core.state.contentRuleLists = answered }
                set = core.state.contentRuleLists ?? answered
            }
            if let cached, cached.set == set { return cached.lists }

            let token = UUID()
            inFlightSets[token] = set.identifiers
            let lists: [WKContentRuleList]
            do {
                lists = try await compiler.compile(
                    identifiers: set.identifiers,
                    source: { [core] identifier in
                        let list = try core.query(ContentRuleListSource(identifier: identifier))
                        guard let path = list.path else { return list.source ?? "" }
                        return try await Self.text(at: path)
                    },
                    store: ruleListStore
                )
            } catch {
                inFlightSets.removeValue(forKey: token)
                if let current = core.state.contentRuleLists, current != set {
                    continue
                }
                throw error
            }
            // A newer set announced while compiling must not be overwritten or
            // swept by an older compilation finishing afterwards; retry for it.
            if let current = core.state.contentRuleLists, current != set {
                inFlightSets.removeValue(forKey: token)
                continue
            }
            // A list that would not compile is tried again on the next ask.
            if lists.count == set.identifiers.count {
                if let cached, cached.set != set { previous = cached.set }
                cached = (set, lists)
            }
            inFlightSets.removeValue(forKey: token)
            scheduleStaleCleanup()
            return lists
        }
    }

    /// Watches `core.state.contentRuleLists` until it changes once, calling
    /// `onChange` on the main actor after the new value is stored.
    func observeRuleListsChange(_ onChange: @escaping @MainActor () -> Void) {
        withObservationTracking {
            _ = core.state.contentRuleLists
        } onChange: {
            Task { @MainActor in onChange() }
        }
    }

    private func scheduleStaleCleanup() {
        let previousCleanup = staleCleanupTask
        staleCleanupTask = Task.detached(priority: .utility) { [weak self] in
            await previousCleanup?.value
            guard let self else { return }
            await self.runStaleCleanup()
        }
    }

    private func runStaleCleanup() async {
        guard let ruleListStore else { return }
        await removeStaleLists(from: ruleListStore)
    }

    /// The rules run to many megabytes, which the main thread never reads.
    @concurrent nonisolated private static func text(at path: String) async throws -> String {
        try String(contentsOfFile: path, encoding: .utf8)
    }

    /// Every identifier that must stay in the store right now: the core's
    /// published set, the cached and previous sets, and any set compiling.
    private func keptIdentifiers() -> Set<String> {
        var kept = Set<String>()
        if let published = core.state.contentRuleLists { kept.formUnion(published.identifiers) }
        if let cached { kept.formUnion(cached.set.identifiers) }
        if let previous { kept.formUnion(previous.identifiers) }
        for identifiers in inFlightSets.values { kept.formUnion(identifiers) }
        return kept
    }

    /// Removes the lists Ohm compiled earlier that no active set names.
    private func removeStaleLists(from store: WKContentRuleListStore) async {
        let available = await BrowserContentRuleListCompiler.availableIdentifiers(store: store)
        for identifier in available
        where Self.ownedPrefixes.contains(where: identifier.hasPrefix) && !keptIdentifiers().contains(identifier) {
            await BrowserContentRuleListCompiler.remove(identifier: identifier, store: store)
        }
    }

    // MARK: - Actions - Isolated Stores

    /// The store the isolated profile `id` names keeps in the caches folder.
    private static func namedIsolatedStore(_ id: String) -> URL {
        let folder = URL.cachesDirectory.appending(
            components: isolatedStorePrefix + "Named", id, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Makes this launch's store and removes it as the process exits. The
    /// stores of isolated launches that ended without removing theirs, such as
    /// one that was killed, go too.
    private static func makeIsolatedStore() -> URL {
        let temporary = FileManager.default.temporaryDirectory
        let folder = temporary.appendingPathComponent("\(isolatedStorePrefix)\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        isolatedStore = folder
        atexit {
            guard let store = BrowserContentRuleListProvider.isolatedStore else { return }
            try? FileManager.default.removeItem(at: store)
        }
        Task.detached(priority: .utility) { removeEndedIsolatedStores(in: temporary) }
        return folder
    }

    /// Removes each isolated store whose process no longer runs. A store whose
    /// process runs, or may run under a reused identifier, stays.
    nonisolated private static func removeEndedIsolatedStores(in temporary: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        for name in names where name.hasPrefix(isolatedStorePrefix) {
            guard let process = pid_t(name.dropFirst(isolatedStorePrefix.count)), process != getpid() else { continue }
            // Signal 0 asks whether the process exists without reaching it.
            guard kill(process, 0) == -1, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(at: temporary.appendingPathComponent(name, isDirectory: true))
        }
    }
}
