import Foundation

/// Completes and compares addresses for the address field, by what the person has open or visited.
enum OrbitPaletteCompletionHelper {
    /// The first known address `query` begins: its site, or once a path is being written, its page.
    static func inlineCompletion(for query: String, historyURLs: [String], tabURLs: [String]) -> AddressCompletion? {
        guard query.count >= 2, !query.contains(where: \.isWhitespace) else { return nil }
        let lower = query.lowercased()
        let wantsPath = lower.contains("/")

        for raw in tabURLs + historyURLs {
            guard let url = URL(string: raw),
                let scheme = url.scheme?.lowercased(),
                scheme == "http" || scheme == "https",
                let rawHost = url.host(), !rawHost.isEmpty
            else { continue }

            let host = OrbitPaletteNavigationItem.stripWWW(rawHost)
            if wantsPath {
                let path = url.path
                guard !path.isEmpty, path != "/" else { continue }
                let display = host + path
                if display.lowercased().hasPrefix(lower), display.count > query.count {
                    return AddressCompletion(
                        typed: query,
                        suffix: String(display.dropFirst(query.count)),
                        accepted: url.absoluteString
                    )
                }
            } else if host.lowercased().hasPrefix(lower), host.count > query.count {
                return AddressCompletion(
                    typed: query,
                    suffix: String(host.dropFirst(query.count)),
                    accepted: "\(scheme)://\(rawHost)"
                )
            }
        }
        return nil
    }
}
