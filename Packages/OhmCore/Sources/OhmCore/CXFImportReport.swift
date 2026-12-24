import Foundation

// MARK: - Types

/// What became of one incoming item. Every item has exactly one.
public enum CXFImportOutcome: Sendable {
    /// Something in the item is new to the vault.
    case added
    /// Nothing in it is new, but a login already there gained something from it.
    case updated
    /// The vault already keeps everything in it that it can hold.
    case alreadyHere
    /// The vault can't hold anything in it.
    case notImported

    // MARK: - Initializers

    init(_ steps: [CXFImportPlan.Step]) {
        self = steps.isEmpty ? .alreadyHere : .updated
        for step in steps {
            switch step {
            case .addLogin, .addPasskey: self = .added
            case .updateLogin: continue
            }
        }
    }
}

/// How many incoming items had each outcome, and the ones the vault couldn't hold in full. The four
/// counts add up to the items recorded. It names titles, so it is shown and never logged or stored.
public struct CXFImportReport: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    // MARK: - Types

    /// An item that isn't in the vault, or is without one of its parts.
    public struct LeftOut: Identifiable, Sendable {
        public let id: Int
        public let title: String
        public let omission: CXFOmission
        /// Whether the rest of the item was imported.
        public let isPartial: Bool
    }

    /// How many items weren't imported for one reason.
    public struct Reason: Identifiable, Sendable {
        public let omission: CXFOmission
        public let count: Int
        public var id: String { omission.id }
    }

    // MARK: - Variables

    public let exporterDisplayName: String
    /// How many items the exporting app sent.
    public let total: Int
    public private(set) var added = 0
    public private(set) var updated = 0
    public private(set) var alreadyHere = 0
    public private(set) var notImported = 0
    /// How many added items share an account with another login that the vault keeps too.
    public private(set) var keptBoth = 0
    public private(set) var leftOut: [LeftOut] = []

    public var recorded: Int { added + updated + alreadyHere + notImported }

    /// Why items weren't imported, adding up to `notImported`.
    public var reasons: [Reason] {
        let counts = Dictionary(grouping: leftOut.filter { !$0.isPartial }, by: \.omission).mapValues(\.count)
        return counts.keys.sorted().map { Reason(omission: $0, count: counts[$0] ?? 0) }
    }

    /// Leaves the titles out.
    public var description: String {
        "total=\(total) added=\(added) updated=\(updated) alreadyHere=\(alreadyHere) notImported=\(notImported) keptBoth=\(keptBoth)"
    }

    public var debugDescription: String { description }

    // MARK: - Initializers

    public init(exporterDisplayName: String, total: Int) {
        self.exporterDisplayName = exporterDisplayName
        self.total = total
    }

    // MARK: - Mutators

    public mutating func record(_ item: CXFImportPlan.Item) {
        switch item.outcome {
        case .added: added += 1
        case .updated: updated += 1
        case .alreadyHere: alreadyHere += 1
        case .notImported: notImported += 1
        }
        if item.keepsBoth { keptBoth += 1 }
        // One row for an item that isn't imported, so the reasons add up; one for each part of one that is.
        let isPartial = item.outcome != .notImported
        for omission in isPartial ? item.omissions : Array(item.omissions.prefix(1)) {
            leftOut.append(
                LeftOut(id: leftOut.count, title: item.title, omission: omission, isPartial: isPartial))
        }
    }
}
