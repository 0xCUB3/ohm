import Foundation
import WebKit

/// Turns the core's rule lists into compiled ones. WebKit refuses a whole list
/// for one rule it cannot read, so a refused list compiles again without the
/// rules at fault, and one that cannot compile at all costs only itself.
@MainActor
final class BrowserContentRuleListCompilerAdapter {
    // MARK: - Static Variables

    /// The most trial compiles one refused list takes. One bad rule among the
    /// most a list holds takes about forty.
    private static let mostTrials = 400

    // MARK: - Actions - Compiling

    /// The compiled lists `identifiers` name, in order: each one `store`
    /// already holds (looked up concurrently), or compiled from the source
    /// `source` answers for it. Throws only when none of them compiles.
    func compile(
        identifiers: [String],
        source: (String) async throws -> String,
        store: WKContentRuleListStore
    ) async throws -> [WKContentRuleList] {
        let lookups = identifiers.map { identifier in
            Task { @MainActor in
                try? await BrowserContentRuleListCompiler.lookUp(
                    identifier: identifier,
                    store: store
                )
            }
        }
        var resolved = [WKContentRuleList?](repeating: nil, count: identifiers.count)
        for (index, lookup) in lookups.enumerated() {
            resolved[index] = await lookup.value
        }
        var lists: [WKContentRuleList] = []
        lists.reserveCapacity(identifiers.count)
        var failure: (any Error)?
        for (index, identifier) in identifiers.enumerated() {
            if let existing = resolved[index] {
                lists.append(existing)
                continue
            }
            do {
                lists.append(try await compile(identifier, from: try await source(identifier), store: store))
            } catch {
                failure = error
            }
        }
        if lists.isEmpty, let failure { throw failure }
        return lists
    }

    private func compile(
        _ identifier: String, from source: String, store: WKContentRuleListStore
    ) async throws -> WKContentRuleList {
        do {
            return try await BrowserContentRuleListCompiler.compile(
                identifier: identifier, source: source, store: store)
        } catch {
            guard let accepted = await acceptedRules(in: source, trial: identifier + ".trial", store: store),
                !accepted.isEmpty
            else { throw error }
            return try await BrowserContentRuleListCompiler.compile(
                identifier: identifier, source: Self.list(of: accepted), store: store)
        }
    }

    // MARK: - Actions - Refused Rules

    /// The rules of `source`, in order, that WebKit accepts, found by halving
    /// what it refuses; nil when no rule is to blame, as when the store cannot
    /// be written. A part still refused once the trials run out is left out.
    private func acceptedRules(in source: String, trial: String, store: WKContentRuleListStore) async -> [String]? {
        guard let rules = await Self.rules(in: source),
            await accepts([Self.harmlessRule], as: trial, in: store)
        else { return nil }
        var accepted: [String] = []
        var parts = [rules[...]]
        var trials = 0
        while let part = parts.popLast() {
            guard !part.isEmpty, trials < Self.mostTrials else { continue }
            trials += 1
            if await accepts(part, as: trial, in: store) {
                accepted.append(contentsOf: part)
            } else if part.count > 1 {
                let middle = part.startIndex + part.count / 2
                // The first half is tried first, which keeps the rules in order.
                parts.append(part[middle...])
                parts.append(part[..<middle])
            }
        }
        await BrowserContentRuleListCompiler.remove(identifier: trial, store: store)
        return accepted
    }

    private func accepts(
        _ rules: ArraySlice<String>, as trial: String, in store: WKContentRuleListStore
    ) async -> Bool {
        let list = try? await BrowserContentRuleListCompiler.compile(
            identifier: trial, source: Self.list(of: rules), store: store)
        return list != nil
    }

    private static let harmlessRule =
        #"{"trigger":{"url-filter":"^https://ohm\\.invalid/"},"action":{"type":"block"}}"#

    private static func list(of rules: some Sequence<String>) -> String {
        "[" + rules.joined(separator: ",") + "]"
    }

    /// Each rule of `source` as its own JSON, or nil when it is no list. A list
    /// runs to many megabytes, which the main thread never reads.
    @concurrent nonisolated private static func rules(in source: String) async -> [String]? {
        guard let rules = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? [Any] else { return nil }
        return rules.compactMap { rule in
            guard JSONSerialization.isValidJSONObject(rule),
                let data = try? JSONSerialization.data(withJSONObject: rule)
            else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }
}
