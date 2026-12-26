import Foundation

/// Completes and compares addresses for the address field, by what the person has open or visited.
enum OrbitPaletteCompletionHelper {
    /// Addresses parsed once, so that typing only looks them up. The earliest address wins, as in the list it came from.
    struct AddressIndex: Sendable {
        // MARK: - Types

        private struct Candidate: Sendable {
            let display: String
            let lowercased: String
            let accepted: String
        }

        // MARK: - Variables

        /// Each site once, by the letter it starts with.
        private var sites: [Character: [Candidate]] = [:]
        /// Each page once, by its site.
        private var pages: [String: [Candidate]] = [:]

        // MARK: - Initializers

        init(_ addresses: some Sequence<String>) {
            var seen = Set<String>()
            for address in addresses {
                guard let url = URL(string: address),
                    let scheme = url.scheme?.lowercased(),
                    scheme == "http" || scheme == "https",
                    let rawHost = url.host()
                else { continue }
                let host = OrbitPaletteNavigationItem.stripWWW(rawHost)
                let site = host.lowercased()
                guard let initial = site.first else { continue }
                if seen.insert(host).inserted {
                    sites[initial, default: []].append(
                        Candidate(display: host, lowercased: site, accepted: "\(scheme)://\(rawHost)"))
                }
                let path = url.path
                guard !path.isEmpty, path != "/" else { continue }
                let display = host + path
                if seen.insert(display).inserted {
                    pages[site, default: []].append(
                        Candidate(display: display, lowercased: display.lowercased(), accepted: url.absoluteString))
                }
            }
        }

        // MARK: - Actions

        /// The first address `query` begins: its site, or once a path is being written, its page.
        func completion(for query: String) -> AddressCompletion? {
            guard !query.isEmpty, !query.contains(where: \.isWhitespace) else { return nil }
            let lower = query.lowercased()
            let candidates =
                if let slash = lower.firstIndex(of: "/") {
                    pages[String(lower[..<slash])]
                } else {
                    lower.first.flatMap { sites[$0] }
                }
            return candidates?.first { $0.lowercased.hasPrefix(lower) && $0.display.count > query.count }.map {
                AddressCompletion(
                    typed: query, suffix: String($0.display.dropFirst(query.count)), accepted: $0.accepted)
            }
        }
    }
}
