import Observation
import WebKit

/// The content rules WebKit's binding compiles once for every page it builds:
/// Ohm's balanced protection, which a Space that blocks content applies.
@MainActor
@Observable
final class WebKitContentRules {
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

    // MARK: - Initializers

    init(provider: (any BrowserContentRuleListProviding)?) {
        self.provider = provider
    }

    // MARK: - Actions - Compiling

    /// Compiles the rules unless the current generation is already prepared.
    func prepare() async {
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
            return nil
        } catch {
            guard generation == target else { return nil }
            errorDescription = error.localizedDescription
            return target
        }
    }

    /// Marks the compiled rules stale so the next preparation compiles their
    /// replacement while resident pages keep the rules already in force.
    func invalidate() {
        generation &+= 1
    }

    /// The rules a Space with `policy` applies: none until they are compiled.
    func ruleLists(for policy: ContentBlockingPolicy) -> [WKContentRuleList] {
        policy.blocksContent ? balancedRuleLists ?? [] : []
    }
}
