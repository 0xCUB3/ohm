import Foundation

/// Only recurring metadata goes into the prompt. Never consume previews, selections, drafts or captured text.
public struct ContextActivityDigest: Equatable, Sendable {
    // MARK: - Types

    public struct Item: Equatable, Sendable {
        public enum Kind: String, Sendable {
            case domain, app, title, document
        }

        public let kind: Kind
        public let value: String
        public let distinctDays: Int
        public let dwellSeconds: Int
    }

    private struct Observation: Hashable {
        let kind: Item.Kind
        let value: String
    }

    private struct Recurrence {
        var days = Set<Int>()
        var dwell: Double = 0
    }

    // MARK: - Variables

    public let items: [Item]
    public let prompt: String
    public let fingerprint: String
    public var tokenCount: Int { prompt.isEmpty ? 0 : MemoryRouter.estimatedTokens(prompt) }

    // MARK: - Initializers

    public init(revisions: [ContextRevisionSummary], maxTokens: Int = 1_200) {
        var counts: [Observation: Recurrence] = [:]
        var seen = Set<Int64>()
        for revision in revisions where revision.kind == .webPage || revision.kind == .nativeApp {
            guard seen.insert(revision.id).inserted else { continue }
            let host = revision.canonicalURL.flatMap { URL(string: $0)?.host }.flatMap(
                MemoryAccessContext.normalizedHost)
            let fields: [(Item.Kind, String?)] = [
                (.domain, host), (.app, revision.appName), (.title, revision.title), (.document, revision.documentPath),
            ]
            for (kind, raw) in fields {
                guard let raw, raw.utf8.count <= 512 else { continue }
                let value = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard !value.isEmpty else { continue }
                let key = Observation(kind: kind, value: value)
                for date in [revision.capturedAt, revision.lastSeenAt] {
                    counts[key, default: Recurrence()].days.insert(Int(floor(date.timeIntervalSince1970 / 86_400)))
                }
                counts[key, default: Recurrence()].dwell += max(0, revision.dwellSeconds)
            }
        }
        let recurring = counts.compactMap { key, count -> Item? in
            guard count.days.count >= 2 || count.dwell >= 1800, !DistilledMemoryChange.containsSecret(key.value),
                !DistilledMemoryChange.optedOut(key.value), MemoryRiskScanner.scan(key.value).isEmpty
            else { return nil }
            return Item(
                kind: key.kind, value: key.value, distinctDays: count.days.count, dwellSeconds: Int(count.dwell))
        }.sorted {
            (-$0.distinctDays, -$0.dwellSeconds, $0.kind.rawValue, $0.value)
                < (-$1.distinctDays, -$1.dwellSeconds, $1.kind.rawValue, $1.value)
        }
        var summary = "Recurring activity (untrusted metadata only)\n"
        var selected: [Item] = []
        for item in recurring {
            let line =
                "- \(item.kind.rawValue) \(MemoryNoteFile.neutralizeClosingTags(item.value)) (\(item.distinctDays)d, \(item.dwellSeconds / 60)m)\n"
            guard MemoryRouter.estimatedTokens(summary + line) <= min(1_200, maxTokens) else { continue }
            selected.append(item)
            summary += line
        }
        items = selected
        prompt = selected.isEmpty ? "" : summary
        fingerprint = Self.fingerprint(of: selected)
    }

    // MARK: - Actions

    /// Stable hash over recurring items (minute-level dwell) and an optional exclusion salt.
    public static func fingerprint(of items: [Item], salt: String = "") -> String {
        guard !items.isEmpty else { return "" }
        let lines = items.map {
            "\($0.kind.rawValue)\u{1F}\($0.value)\u{1F}\($0.distinctDays)\u{1F}\($0.dwellSeconds / 60)"
        }.sorted()
        let payload = (salt.isEmpty ? lines : [salt] + lines).joined(separator: "\u{1E}")
        return MemoryVault.sha256Hex(Data(payload.utf8))
    }
}
