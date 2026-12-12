import Foundation

/// Quarantine gate governing proposed memories: Private Spaces never publish/index, web-derived
/// memories remain quarantined until exact-hash accepted, and risk chips disable bulk keep.
public struct MemoryQuarantineGate: Sendable, Equatable, Codable {
    public var isPrivateSpace: Bool = false
    public var isWebDerived: Bool = false
    public var hashAccepted: Bool = false
    public var hasRiskChip: Bool = false
    public var bulkKeepAllowed: Bool = true
    public var publishedReadable: Bool = false
    public var indexedInFTS: Bool = false

    public init() {}

    // gdp: law Private space never publishes or indexes memory: isPrivateSpace implies (!publishedReadable && !indexedInFTS)
    // gdp: law Web-derived memory stays hidden until hash-accepted: (isWebDerived && !hashAccepted) implies (!publishedReadable && !indexedInFTS)
    // gdp: law Risk chip disables bulk keep: hasRiskChip implies !bulkKeepAllowed
    // gdp: law FTS index only contains published memory: indexedInFTS implies publishedReadable

    public mutating func indexIfPublished() {
        if isPrivateSpace || (isWebDerived && !hashAccepted) || !publishedReadable {
            indexedInFTS = false
        } else {
            indexedInFTS = true
        }
    }

    public mutating func reject() {
        hashAccepted = false
        publishedReadable = false
        indexedInFTS = false
    }

    public mutating func acceptExactHash() {
        if isPrivateSpace {
            publishedReadable = false
            indexedInFTS = false
            return
        }
        hashAccepted = true
        publishedReadable = true
    }

    public mutating func propose(isPrivate: Bool, webDerived: Bool, riskChip: Bool) {
        isPrivateSpace = isPrivate
        isWebDerived = webDerived
        hashAccepted = false
        hasRiskChip = riskChip
        bulkKeepAllowed = !riskChip && !isPrivate
        indexedInFTS = false
        if isPrivate || webDerived {
            publishedReadable = false
        } else {
            publishedReadable = true
        }
    }
}
