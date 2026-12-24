import Foundation

// MARK: - Types

/// Role/kind of a lightweight turn summary considered by `OhmHandoffBudget`.
public enum OhmHandoffItemKind: String, Codable, Sendable, Equatable {
    case user
    case assistant
    case toolSummary
    case fileChange
    case commandOutput
    case compaction
}

/// Lightweight turn record packed into a thread handoff, fork, or model switch context.
public struct OhmHandoffTurn: Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: OhmHandoffItemKind
    public let text: String
    public let isCompaction: Bool

    public init(id: String, kind: OhmHandoffItemKind, text: String, isCompaction: Bool = false) {
        self.id = id
        self.kind = kind
        self.text = text
        self.isCompaction = isCompaction || kind == .compaction
    }
}

/// Result of packing history under a clamped token and byte budget.
public struct OhmHandoffSelection: Sendable, Equatable {
    public let turns: [OhmHandoffTurn]
    public let omittedTurnIDs: [String]
    public let recoveryHint: String?
    public let tokenCap: Int
    public let byteCap: Int
    public let estimatedTokens: Int
    public let byteCount: Int
}

/// Priority history packer matching T3 Code's `selectHistory` adaptive handoff budget.
public struct OhmHandoffBudget: Sendable {
    // MARK: - Static Variables

    public static let defaultTokenCap = 16_000
    public static let minTokenCap = 1_024
    public static let maxTokenCap = 64_000
    public static let maxByteCap = 64_000
    public static let commandTailChars = 2_000
    private static let maxListedOmittedIDs = 24

    // MARK: - Variables

    public let tokenCap: Int
    public let byteCap: Int

    // MARK: - Initializers

    public init(tokenCap: Int = OhmHandoffBudget.defaultTokenCap) {
        let clamped = Self.clampTokenCap(tokenCap)
        self.tokenCap = clamped
        self.byteCap = min(Self.maxByteCap, clamped * 4)
    }

    // MARK: - Actions - Packing

    /// Clamps a requested token budget into `[1_024, 64_000]`.
    public static func clampTokenCap(_ raw: Int) -> Int { min(max(raw, minTokenCap), maxTokenCap) }

    /// Selects prioritized turns within `tokenCap` and `min(64_000, tokenCap * 4)` bytes.
    public static func selectHistory(
        _ turns: [OhmHandoffTurn], tokenCap: Int = defaultTokenCap, threadID: String? = nil
    ) -> OhmHandoffSelection {
        OhmHandoffBudget(tokenCap: tokenCap).selectHistory(turns, threadID: threadID)
    }

    /// Packs `turns` in priority order: latest user, latest assistant, first user, latest file-change/tool-summary,
    /// then remaining full turns walking backwards until budget fills.
    public func selectHistory(_ turns: [OhmHandoffTurn], threadID: String? = nil) -> OhmHandoffSelection {
        let normalized = turns.map(Self.normalize)
        var chosen: [Int: OhmHandoffTurn] = [:]
        var usedBytes = 0

        func addPriority(_ index: Int?) {
            guard let index, chosen[index] == nil else { return }
            let turn = normalized[index]
            let cost = Self.byteCost(of: turn)
            if usedBytes + cost <= byteCap {
                chosen[index] = turn
                usedBytes += cost
            } else if usedBytes < byteCap {
                let room = max(0, byteCap - usedBytes - Self.framingBytes(for: turn))
                guard room > 0 else { return }
                let trimmedText = Self.trimToUTF8Bytes(turn.text, maxBytes: room)
                guard !trimmedText.isEmpty else { return }
                let trimmed = OhmHandoffTurn(
                    id: turn.id, kind: turn.kind, text: trimmedText, isCompaction: turn.isCompaction)
                chosen[index] = trimmed
                usedBytes += Self.byteCost(of: trimmed)
            }
        }

        addPriority(normalized.lastIndex { $0.kind == .user && !$0.isCompaction })
        addPriority(normalized.lastIndex { $0.kind == .assistant && !$0.isCompaction })
        addPriority(normalized.firstIndex { $0.kind == .user && !$0.isCompaction })
        addPriority(normalized.lastIndex { $0.kind == .fileChange || $0.kind == .toolSummary })

        for index in stride(from: normalized.count - 1, through: 0, by: -1) where chosen[index] == nil {
            let turn = normalized[index]
            let cost = Self.byteCost(of: turn)
            if usedBytes + cost <= byteCap {
                chosen[index] = turn
                usedBytes += cost
            }
        }

        let ordered = chosen.keys.sorted().compactMap { chosen[$0] }
        let omittedIDs = normalized.indices.compactMap { chosen[$0] == nil ? normalized[$0].id : nil }
        return OhmHandoffSelection(
            turns: ordered,
            omittedTurnIDs: omittedIDs,
            recoveryHint: Self.makeRecoveryHint(omittedIDs: omittedIDs, threadID: threadID),
            tokenCap: tokenCap,
            byteCap: byteCap,
            estimatedTokens: usedBytes == 0 ? 0 : (usedBytes + 3) / 4,
            byteCount: usedBytes)
    }

    /// Formats a packed handoff selection into a compact context block with recovery instructions.
    public static func render(_ selection: OhmHandoffSelection) -> String {
        var lines = selection.turns.map { "[\($0.id) \($0.kind.rawValue)] \($0.text)" }
        if let hint = selection.recoveryHint { lines.append(hint) }
        return lines.joined(separator: "\n")
    }

    // MARK: - Actions - Helpers

    private static func normalize(_ turn: OhmHandoffTurn) -> OhmHandoffTurn {
        guard turn.kind == .commandOutput, turn.text.utf16.count > commandTailChars else { return turn }
        return OhmHandoffTurn(
            id: turn.id, kind: turn.kind,
            text: HarnessEvent.truncateTail(turn.text, maxChars: commandTailChars),
            isCompaction: turn.isCompaction)
    }

    private static func framingBytes(for turn: OhmHandoffTurn) -> Int {
        turn.id.utf8.count + turn.kind.rawValue.utf8.count + 4
    }

    private static func byteCost(of turn: OhmHandoffTurn) -> Int {
        framingBytes(for: turn) + turn.text.utf8.count
    }

    private static func trimToUTF8Bytes(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let suffix = HarnessEvent.truncateTail(text, maxChars: maxBytes)
        if suffix.utf8.count <= maxBytes { return suffix }
        let view = suffix.utf8
        var start = view.index(view.startIndex, offsetBy: view.count - maxBytes)
        while start < view.endIndex && start.samePosition(in: suffix) == nil { start = view.index(after: start) }
        guard let valid = start.samePosition(in: suffix) else { return "" }
        return String(suffix[valid...])
    }

    private static func makeRecoveryHint(omittedIDs: [String], threadID: String?) -> String? {
        guard !omittedIDs.isEmpty else { return nil }
        let listed = omittedIDs.prefix(maxListedOmittedIDs).joined(separator: ", ")
        let extra = omittedIDs.count > maxListedOmittedIDs ? " (+\(omittedIDs.count - maxListedOmittedIDs) more)" : ""
        let target = threadID.map { " for thread \($0)" } ?? ""
        return "Omitted \(omittedIDs.count) earlier turn(s) [\(listed)\(extra)]. "
            + "Use thread_read\(target) to inspect omitted history."
    }
}
