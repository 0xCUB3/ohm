import WebKit

@MainActor
final class BrowserContentRuleListCompilerAdapter {
    /// The compiled lists `identifiers` name, in order: each one `store`
    /// already holds (looked up concurrently), or compiled from the source
    /// `source` answers for it.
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
        for (index, identifier) in identifiers.enumerated() {
            if let existing = resolved[index] {
                lists.append(existing)
            } else {
                lists.append(
                    try await BrowserContentRuleListCompiler.compile(
                        identifier: identifier,
                        source: try await source(identifier),
                        store: store
                    )
                )
            }
        }
        return lists
    }
}
