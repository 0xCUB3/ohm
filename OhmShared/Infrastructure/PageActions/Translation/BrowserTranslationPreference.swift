import Foundation
@preconcurrency import Translation

/// What Apple's translation models can do for a pair of languages on this
/// device, and what the person reads.
enum BrowserTranslationPreference {
    // MARK: - Types

    enum Support: Equatable, Sendable {
        /// The models are here. `isFast` for Apple's low-latency ones.
        case installed(isFast: Bool)
        /// Apple offers to download them once the person translates.
        case downloadable(isFast: Bool)
        case unsupported
    }

    // MARK: - Static Variables

    /// Apple's checkers, made once and kept while Ohm runs. Each checker
    /// opens a language-status stream to Apple's translation service and
    /// closes it when released. Ohm crashed in Translation's stream
    /// bookkeeping while checkers were being made and released in parallel, so
    /// every check shares these. `LanguageAvailability` isn't marked
    /// `Sendable`; parallel checks on one checker rely on Apple guarding its
    /// own state, which is why Translation is imported `@preconcurrency`.
    @MainActor private static let standardAvailability = LanguageAvailability()
    /// Apple's low-latency models, or nil where they don't exist.
    @MainActor private static let fastAvailability: LanguageAvailability? = {
        guard #available(iOS 26.4, macOS 26.4, *) else { return nil }
        return LanguageAvailability(preferredStrategy: .lowLatency)
    }()

    // MARK: - Actions - Languages

    /// What Apple can do from `source` to `target`. Models already on the
    /// device come before ones it would have to download.
    @MainActor static func support(from source: String, to target: String) async -> Support {
        let from = Locale.Language(identifier: source)
        let to = Locale.Language(identifier: target)
        let standard = await standardAvailability.status(from: from, to: to)
        if standard == .installed { return .installed(isFast: false) }
        let fast = await fastAvailability?.status(from: from, to: to) ?? .unsupported
        if fast == .installed { return .installed(isFast: true) }
        if standard == .supported { return .downloadable(isFast: false) }
        return fast == .supported ? .downloadable(isFast: true) : .unsupported
    }

    /// Whether the person reads `language`, whatever its region.
    nonisolated static func reads(_ language: String, preferred: [String]) -> Bool {
        let matches = try? OhmKernel.answer(LanguagesMatching(language: language, candidates: preferred)).matches
        return matches?.contains(true) == true
    }
}
