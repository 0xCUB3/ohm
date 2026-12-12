import Foundation

/// Registrable-domain (eTLD+1) helpers used for host rules, site policies, and affinity.
public enum PublicSuffix {
    /// Public suffixes with two or more labels. Single-label TLDs need no entry: the
    /// fallback is always "last two labels".
    private static let multiLabelSuffixes: Set<String> = [
        // United Kingdom
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk", "ltd.uk", "plc.uk", "sch.uk", "nhs.uk",
        // Australia, New Zealand
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "id.au",
        "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz", "school.nz",
        // Japan
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "ed.jp", "gr.jp", "lg.jp",
        // India
        "co.in", "net.in", "org.in", "firm.in", "gen.in", "ind.in", "ac.in", "edu.in", "gov.in", "res.in",
        // Brazil
        "com.br", "net.br", "org.br", "gov.br", "edu.br", "art.br", "blog.br", "ind.br",
        // Other country-code suffixes
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn", "com.mx", "com.ar", "co.za", "com.tr",
        "com.hk", "com.sg", "com.tw", "co.kr", "or.kr", "co.id", "com.my", "com.ph", "com.vn",
        "com.ua", "co.il",
        // Hosting platforms where each customer gets a registrable name
        "github.io", "gitlab.io", "vercel.app", "netlify.app", "pages.dev", "workers.dev", "web.app",
        "firebaseapp.com", "appspot.com", "amazonaws.com", "s3.amazonaws.com", "cloudfront.net",
        "herokuapp.com", "azurewebsites.net", "fly.dev", "onrender.com", "surge.sh", "glitch.me",
        "pythonanywhere.com", "blogspot.com", "wordpress.com", "ngrok.io", "r2.dev"
    ]

    public static func etldPlusOne(for url: URL) -> String {
        etldPlusOne(for: url.host ?? "")
    }

    /// Returns the registrable domain for `host`, e.g. `bbc.co.uk` for `www.bbc.co.uk`.
    /// Hosts with no registrable part (IP addresses, `localhost`, bare suffixes) come back as-is.
    public static func etldPlusOne(for host: String) -> String {
        let normalized = normalizedHost(host)
        let labels = normalized.split(separator: ".").map(String.init)
        guard labels.count > 1, !normalized.contains(":"), !isIPv4(labels) else { return normalized }

        // The leftmost matching suffix is the longest one, which is what the PSL rules pick.
        for start in labels.indices where multiLabelSuffixes.contains(labels[start...].joined(separator: ".")) {
            return start == 0 ? normalized : labels[(start - 1)...].joined(separator: ".")
        }
        return labels.suffix(2).joined(separator: ".")
    }

    /// Lowercases, trims whitespace, strips IPv6 brackets and trailing dots.
    static func normalizedHost(_ host: String) -> String {
        // Hosts are almost always lowercase letters, digits, "-", "." already (0x2D...0x39 also spans "/"),
        // which the steps below would leave unchanged, so return them without trimming or copying.
        if host.utf8.last != UInt8(ascii: "."), host.utf8.allSatisfy({ (0x61...0x7A).contains($0) || (0x2D...0x39).contains($0) }) {
            return host
        }
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("["), value.hasSuffix("]") {
            value.removeFirst()
            value.removeLast()
        }
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    /// True when `host` equals `domain` or is a subdomain of it.
    static func isHost(_ host: String, orUnder domain: String) -> Bool {
        // Compares contiguous UTF-8 instead of allocating "." + domain for every candidate domain.
        var (host, domain) = (host, domain)
        return host.withUTF8 { h in
            domain.withUTF8 { d in
                let start = h.count - d.count
                return start >= 0 && (start == 0 || h[start - 1] == UInt8(ascii: ".")) && h[start...].elementsEqual(d)
            }
        }
    }

    private static func isIPv4(_ labels: [String]) -> Bool {
        labels.count == 4 && labels.allSatisfy { UInt8($0) != nil }
    }
}
