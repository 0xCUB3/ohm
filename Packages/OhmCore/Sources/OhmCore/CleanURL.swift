import Foundation

public struct CleanURLResult: Sendable {
    public let url: URL
    public let removedCount: Int
}

/// Strips tracking parameters and unwraps redirectors. Pure and deterministic.
public enum CleanURL {
    private static let globalTrackingNames: Set<String> = [
        "fbclid", "gclid", "gbraid", "wbraid", "dclid", "msclkid", "yclid", "twclid", "ttclid",
        "li_fat_id", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok", "igshid", "igsh",
        "oly_anon_id", "oly_enc_id", "vero_id", "rb_clickid", "srsltid", "_gl", "rdid"
    ]

    /// Exact registrable domains. A prefix test would also accept look-alikes such as `google.evil`.
    private static let googleDomains = [
        "google.com", "google.co.uk", "google.de", "google.fr", "google.es", "google.it", "google.nl",
        "google.ca", "google.com.au", "google.co.jp", "google.co.in", "google.com.br", "google.com.mx",
        "google.co.kr", "google.ch", "google.at", "google.be", "google.se", "google.pl", "google.ie"
    ]
    private static let amazonDomains = [
        "amazon.com", "amazon.co.uk", "amazon.de", "amazon.fr", "amazon.es", "amazon.it", "amazon.nl",
        "amazon.ca", "amazon.com.au", "amazon.co.jp", "amazon.in", "amazon.com.br", "amazon.com.mx",
        "amazon.se", "amazon.pl", "amazon.sg", "amazon.ae", "amazon.sa", "amazon.com.tr", "amazon.com.be"
    ]

    /// Unwraps redirect hops, then removes tracking parameters and canonicalizes Amazon product URLs.
    /// `removedCount` counts stripped query items, stripped path segments, and unwrapped redirects.
    public static func clean(_ url: URL) -> CleanURLResult {
        var current = url
        var removed = 0
        while let target = unwrapRedirect(current) {
            current = target
            removed += 1
        }

        let host = PublicSuffix.normalizedHost(current.host ?? "")
        // Without a query only Amazon paths can change, so most such URLs skip URLComponents entirely.
        guard current.query != nil || isAmazon(host),
              var parts = URLComponents(url: current, resolvingAgainstBaseURL: false) else {
            return CleanURLResult(url: current, removedCount: removed)
        }

        let hostNames = hostScopedNames(for: host)
        let queryBefore = parts.percentEncodedQueryItems?.count ?? 0
        let segmentsBefore = pathSegments(of: parts).count

        let kept = (parts.percentEncodedQueryItems ?? []).filter {
            let name = $0.name.lowercased()
            return !(name.hasPrefix("utm_") || globalTrackingNames.contains(name) || hostNames.contains(name))
        }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept

        var segments = pathSegments(of: parts)
        if isAmazon(host) {
            if let index = segments.indices.first(where: { i in
                i + 1 < segments.count && ["dp", "product"].contains(segments[i]) && isASIN(segments[i + 1])
            }) {
                segments = ["dp", segments[index + 1]]
                parts.percentEncodedQueryItems = nil
                parts.fragment = nil
            } else {
                segments.removeAll { $0.hasPrefix("ref=") }
            }
        }
        if segments.count != segmentsBefore {
            parts.percentEncodedPath = "/" + segments.joined(separator: "/")
        }

        let stripped = (queryBefore - (parts.percentEncodedQueryItems?.count ?? 0)) + (segmentsBefore - segments.count)
        // Already-clean URLs come back untouched instead of being re-serialized. Amazon canonicalization
        // can drop only the fragment, which `stripped` does not count.
        let unchanged = stripped == 0 && (parts.fragment != nil || current.fragment == nil)
        return CleanURLResult(url: unchanged ? current : parts.url ?? current, removedCount: removed + stripped)
    }

    /// Markdown link with `]` escaped in the title and parentheses percent-encoded in the target.
    public static func markdownLink(title: String, url: URL) -> String {
        let safeTitle = title.replacingOccurrences(of: "]", with: "\\]")
        let safeURL = url.absoluteString
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
        return "[\(safeTitle)](\(safeURL))"
    }

    // MARK: - Redirect unwrapping

    private static func unwrapRedirect(_ url: URL) -> URL? {
        let host = PublicSuffix.normalizedHost(url.host ?? "")
        let names: [String]
        if url.path == "/url", matches(host, googleDomains) {
            names = ["q", "url"]
        } else if host == "l.facebook.com" || host == "lm.facebook.com", url.path == "/l.php" {
            names = ["u"]
        } else if host == "out.reddit.com" {
            names = ["url"]
        } else if host.hasSuffix(".safelinks.protection.outlook.com") {
            names = ["url"]
        } else {
            return nil  // Most URLs are not redirectors, so skip decoding their query.
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for name in names {
            guard let value = items.first(where: { $0.name == name })?.value,
                  let inner = URL(string: value),
                  let scheme = inner.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  inner.host?.isEmpty == false else { continue }
            return inner
        }
        return nil
    }

    // MARK: - Host-scoped rules

    private static func hostScopedNames(for host: String) -> Set<String> {
        var names: Set<String> = []
        if matches(host, ["youtube.com", "youtu.be"]) { names.formUnion(["si", "pp", "feature"]) }
        if matches(host, ["open.spotify.com"]) { names.insert("si") }
        if matches(host, ["x.com", "twitter.com"]) { names.formUnion(["s", "t"]) }
        if matches(host, ["nytimes.com"]) { names.insert("smid") }
        if isAmazon(host) { names.formUnion(["ref", "ref_"]) }
        return names
    }

    private static func isAmazon(_ host: String) -> Bool {
        matches(host, amazonDomains)
    }

    private static func matches(_ host: String, _ domains: [String]) -> Bool {
        domains.contains { PublicSuffix.isHost(host, orUnder: $0) }
    }

    private static func isASIN(_ value: String) -> Bool {
        value.count == 10 && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static func pathSegments(of parts: URLComponents) -> [String] {
        (parts.percentEncodedPath).split(separator: "/").map(String.init)
    }
}
