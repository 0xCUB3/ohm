import Foundation

/// Decides which Space an external link opens in. Pure: callers pass in state.
public enum LinkRouter {
    private static let affinityWindow: TimeInterval = 30 * 24 * 3600
    private static let affinityMinVisits = 5
    private static let affinityShare = 0.8
    private static let correctionWindow: TimeInterval = 10 * 60

    /// Precedence: explicit host rule, then app rule, then implicit affinity, then `fallbackSpaceID`.
    /// Private Spaces never receive routed links, even from a learned correction, and their visits never feed affinity.
    public static func targetSpaceID(
        for url: URL,
        sourceBundleID: String?,
        spaces: [BrowserSpace],
        rules: [RouteRule],
        history: [HistoryEntry],
        fallbackSpaceID: UUID,
        now: Date = Date()
    ) -> UUID {
        let kindByID = Dictionary(spaces.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        func isRoutable(_ spaceID: UUID) -> Bool {
            guard let kind = kindByID[spaceID] else { return false }
            return kind != .private
        }
        let host = PublicSuffix.etldPlusOne(for: url)

        if let rule = rules.last(where: {
            !$0.host.isEmpty && PublicSuffix.etldPlusOne(for: $0.host) == host && isRoutable($0.spaceID)
        }) {
            return rule.spaceID
        }

        if let bundleID = sourceBundleID, !bundleID.isEmpty,
           let rule = rules.last(where: {
               $0.host.isEmpty && $0.sourceBundleID == bundleID && isRoutable($0.spaceID)
           }) {
            return rule.spaceID
        }

        let cutoff = now.addingTimeInterval(-affinityWindow)
        var visits: [UUID: Int] = [:]
        for entry in history where entry.etld1 == host && entry.lastVisit >= cutoff && isRoutable(entry.spaceID) {
            visits[entry.spaceID, default: 0] += entry.visitCount
        }
        let total = visits.values.reduce(0, +)
        if total >= affinityMinVisits,
           let top = visits.max(by: { $0.value < $1.value }),
           Double(top.value) >= affinityShare * Double(total) {
            return top.key
        }

        return fallbackSpaceID
    }

    /// A tab opened externally is a correction candidate for 10 minutes after it opened.
    public static func shouldLearnCorrection(tab: BrowserTab, now: Date) -> Bool {
        guard tab.openedBy == .external else { return false }
        let age = now.timeIntervalSince(tab.openedAt)
        return age >= 0 && age <= correctionWindow
    }
}
