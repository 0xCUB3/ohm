import CoreGraphics
import Foundation

/// Keeps divider updates local until the interaction commits.
struct BrowserSplitWidthTransaction: Equatable {
    // MARK: - Static Variables

    private static let minimumMeaningfulChange = 0.0005

    // MARK: - Types

    struct Resize {
        let groupID: UUID?
        let expectedMembers: [UUID]
        let fractions: [Double]
    }

    private struct Drag: Equatable {
        let baseline: [Double]
        let width: CGFloat
        let gap: CGFloat
    }

    // MARK: - Variables

    private var fractions: [Double]
    private var settled: [Double]
    private var groupID: UUID?
    private var members: [UUID] = []
    private var drag: Drag?
    private var isInvalidated = false

    // MARK: - Initializers

    init(persistedFractions: [Double]) {
        let fractions = BrowserSplitColumnLayout.normalizedFractions(persistedFractions)
        self.fractions = fractions
        settled = fractions
    }

    // MARK: - Actions - Layout

    /// The practice row supplies its own local seed.
    mutating func begin(fractions: [Double]) {
        let normalized = BrowserSplitColumnLayout.normalizedFractions(fractions)
        self.fractions = normalized
        settled = normalized
        drag = nil
        isInvalidated = false
    }

    /// A publication can replace the row while the pointer is still down.
    mutating func synchronize(with cards: ShownCards) {
        guard !matches(cards) else { return }
        isInvalidated = isInvalidated || drag != nil
        drag = nil
        groupID = cards.splitGroupID
        members = cards.tabIDs
        settled = cards.columnShares
        fractions = settled
    }

    /// Draw the accepted shares immediately when a batch changes the row.
    /// While carrying a card, each share follows the card it belongs to.
    func shares(drawing ids: [UUID], cards: ShownCards?) -> [Double] {
        guard let cards, cards.tabIDs.count == cards.columnShares.count else {
            return BrowserSplitColumnLayout.seedFractions(persisted: fractions, memberCount: ids.count)
        }
        let shares = matches(cards) ? fractions : cards.columnShares
        if ids == cards.tabIDs { return shares }
        let byTab = Dictionary(uniqueKeysWithValues: zip(cards.tabIDs, shares))
        let ordered = ids.compactMap { byTab[$0] }
        return ordered.count == ids.count ? ordered : BrowserSplitColumnLayout.equalFractions(count: ids.count)
    }

    private func matches(_ cards: ShownCards) -> Bool {
        groupID == cards.splitGroupID && members == cards.tabIDs && settled == cards.columnShares
    }

    // MARK: - Actions - Resizing

    mutating func resize(
        dividerIndex: Int, delta: CGFloat, containerWidth: CGFloat, gap: CGFloat
    ) {
        guard !isInvalidated else { return }
        let active: Drag
        if let drag {
            guard drag.width == containerWidth, drag.gap == gap else {
                cancel()
                isInvalidated = true
                return
            }
            active = drag
        } else {
            guard
                let baseline = BrowserSplitColumnLayout.renderedFractions(
                    containerWidth: containerWidth, fractions: settled, gap: gap)
            else { return }
            active = Drag(baseline: baseline, width: containerWidth, gap: gap)
            drag = active
        }
        let next = BrowserSplitColumnLayout.fractionsAfterResize(
            fractions: active.baseline, dividerIndex: dividerIndex, delta: delta,
            containerWidth: containerWidth, gap: gap)
        fractions = Self.differs(next, active.baseline) ? next : settled
    }

    mutating func commit() -> Resize? {
        defer { cancel() }
        guard !isInvalidated, drag != nil, Self.differs(fractions, settled) else { return nil }
        let result = Resize(groupID: groupID, expectedMembers: members, fractions: fractions)
        if groupID == nil { settled = fractions }
        return result
    }

    mutating func cancel() {
        drag = nil
        isInvalidated = false
        fractions = settled
    }

    private static func differs(_ fractions: [Double], _ other: [Double]) -> Bool {
        fractions.count != other.count
            || zip(fractions, other).contains { pair in
                abs(pair.0 - pair.1) >= minimumMeaningfulChange
            }
    }
}
