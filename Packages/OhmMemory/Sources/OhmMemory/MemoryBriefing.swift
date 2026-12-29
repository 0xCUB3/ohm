import Foundation

// MARK: - Types

public struct MemoryBriefingResult: Equatable, Sendable {
    public let markdown: String
    public let noteIDs: [String]
    public let tokenCount: Int
    public var isEmpty: Bool { noteIDs.isEmpty }
    public static let empty = Self(markdown: "", noteIDs: [], tokenCount: 0)
}

struct MemoryBriefingCache: Sendable {
    let owners: [MemoryOwner]
    let budget: Int
    let notes: [MemoryRouteCandidate]
    let result: MemoryBriefingResult
}

extension MemoryVault {
    /// The last briefing is disposable. Check stamps even on a cache hit so external edits cannot bypass approval.
    public func renderCoreBriefing(
        for spaceID: UUID?, isPrivateSpace: Bool, isLockedSpace: Bool, maxTokens: Int = 350,
        preferences: MemoryLearningPreferences? = nil
    ) async -> MemoryBriefingResult {
        var gate = MemoryDeliveryGate()
        gate.begin(isPrivateSpace: isPrivateSpace, budget: maxTokens, isLockedSpace: isLockedSpace)
        guard gate.openStore(), maxTokens > 0, let searchIndex else { return .empty }
        var visible = MemoryAccessContext(spaceID: spaceID?.uuidString, isPrivateSpace: false).visibleOwners
        if let spaceID, preferences?.separateMemorySpaceIDs.contains(spaceID) == true { visible = [.space(spaceID)] }
        let owners = visible
        let now = nowProvider()
        if let cached = briefingCache, cached.owners == owners, cached.budget == maxTokens,
            cached.notes.allSatisfy({ ($0.expiresAt ?? .distantFuture) > now }),
            staleCandidatePaths(in: cached.notes).isEmpty
        {
            try? await searchIndex.recordDelivery(ids: cached.result.noteIDs, at: now)
            return cached.result
        }

        let expectedRevision = revision
        guard let candidates = try? await indexValue({ try await $0.briefingCandidates(owners: owners, now: now) }),
            revision == expectedRevision
        else { return .empty }
        var markdown = "### User memory (quoted reference)\n"
        var selected: [MemoryRouteCandidate] = []
        let prefix = rootDirectory.path + "/"
        for note in MemoryRouter.rank(candidates, now: now) {
            let line = "- " + note.excerpt.split(whereSeparator: \.isWhitespace).joined(separator: " ") + "\n"
            let cost = MemoryRouter.estimatedTokens(markdown + line) - gate.spent
            guard
                gate.offer(
                    cost: cost, approved: note.isCurrentOnDisk(rootPrefix: prefix),
                    visible: owners.contains(note.owner), muted: false,
                    expired: (note.expiresAt ?? .distantFuture) <= now)
            else { continue }
            markdown += line
            selected.append(note)
        }
        guard !selected.isEmpty else { return .empty }
        let result = MemoryBriefingResult(markdown: markdown, noteIDs: selected.map(\.id), tokenCount: gate.spent)
        briefingCache = MemoryBriefingCache(owners: owners, budget: maxTokens, notes: selected, result: result)
        try? await searchIndex.recordDelivery(ids: result.noteIDs, at: now)
        return result
    }
}
