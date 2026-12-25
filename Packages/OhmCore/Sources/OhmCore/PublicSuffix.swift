import Foundation

/// Registrable-domain (eTLD+1) helpers used for host rules, site policies, and affinity.
public enum PublicSuffix {
    /// Public suffixes with two or more labels. Single-label TLDs need no entry: the
    /// fallback is always "last two labels".
    private static let multiLabelSuffixes: Set<String> = [
        // United Kingdom
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk", "ltd.uk", "plc.uk", "sch.uk", "nhs.uk", "mod.uk",
        // Australia, New Zealand
        "com.au", "net.au", "org.au", "edu.au", "gov.au", "id.au",
        "co.nz", "net.nz", "org.nz", "govt.nz", "ac.nz", "school.nz",
        // Japan
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp", "ed.jp", "gr.jp", "lg.jp",
        // India
        "co.in", "net.in", "org.in", "firm.in", "gen.in", "ind.in", "ac.in", "edu.in", "gov.in", "res.in",
        // Brazil
        "com.br", "net.br", "org.br", "gov.br", "edu.br", "art.br", "blog.br", "ind.br",
        // Americas
        "com.mx", "org.mx", "gob.mx", "edu.mx",
        "com.ar", "org.ar", "gov.ar",
        "com.co", "org.co", "net.co", "edu.co", "gov.co",
        "com.pe", "org.pe", "net.pe", "gob.pe", "edu.pe",
        "com.uy", "org.uy", "net.uy", "gub.uy", "edu.uy",
        "com.ec", "org.ec", "net.ec", "gob.ec", "edu.ec",
        "com.ve", "org.ve", "net.ve", "gob.ve", "edu.ve",
        "com.gt", "org.gt", "net.gt", "gob.gt", "edu.gt",
        "com.do", "org.do", "net.do", "gob.do", "edu.do",
        "com.cl",
        // Europe
        "com.tr", "org.tr", "net.tr", "gov.tr", "edu.tr",
        "com.ua", "org.ua", "net.ua", "gov.ua", "edu.ua",
        "com.pl", "net.pl", "org.pl", "gov.pl", "edu.pl",
        "com.es", "org.es", "gob.es", "edu.es",
        "com.pt", "org.pt", "gov.pt", "edu.pt",
        "co.at", "or.at", "com.ro", "org.ro", "com.gr", "org.gr",
        "com.cy", "com.hr", "com.mt", "com.ru", "org.ru", "net.ru",
        // Asia-Pacific
        "com.cn", "net.cn", "org.cn", "gov.cn", "edu.cn",
        "com.hk", "org.hk", "net.hk", "gov.hk", "edu.hk",
        "com.sg", "org.sg", "net.sg", "gov.sg", "edu.sg",
        "com.tw", "org.tw", "net.tw", "gov.tw", "edu.tw",
        "co.kr", "or.kr", "ne.kr", "ac.kr", "go.kr",
        "co.id", "or.id", "ac.id", "go.id", "net.id", "web.id",
        "com.my", "org.my", "net.my", "gov.my", "edu.my",
        "com.ph", "org.ph", "net.ph", "gov.ph", "edu.ph",
        "com.vn", "org.vn", "net.vn", "gov.vn", "edu.vn",
        "com.pk", "org.pk", "net.pk", "gov.pk", "edu.pk",
        "co.th", "or.th", "ac.th", "go.th", "in.th", "net.th",
        "com.bd", "org.bd", "net.bd", "gov.bd", "edu.bd", "ac.bd",
        "com.lk", "org.lk", "gov.lk", "edu.lk", "com.np",
        // Middle East & Africa
        "co.il", "org.il", "net.il", "ac.il", "gov.il",
        "com.sa", "net.sa", "org.sa", "gov.sa", "edu.sa",
        "com.eg", "org.eg", "gov.eg", "edu.eg",
        "com.lb", "org.lb", "gov.lb", "edu.lb",
        "com.kw", "org.kw", "gov.kw", "edu.kw",
        "com.qa", "org.qa", "gov.qa", "edu.qa",
        "com.om", "org.om", "gov.om", "edu.om",
        "com.bh", "org.bh", "gov.bh", "edu.bh",
        "co.za", "org.za", "net.za", "gov.za", "ac.za", "edu.za",
        "com.ng", "org.ng", "net.ng", "gov.ng", "edu.ng",
        "co.ke", "or.ke", "ac.ke", "go.ke",
        "co.tz", "or.tz", "ac.tz", "go.tz",
        "co.ug", "or.ug", "ac.ug", "go.ug",
        "com.gh", "org.gh", "gov.gh", "edu.gh",
        "co.ma", "org.ma", "gov.ma", "ac.ma",
        "co.tn", "org.tn", "gov.tn",
        // Shared multi-tenant hosting platforms where each customer gets a registrable name
        "myshopify.com", "azurestaticapps.net", "azurewebsites.net", "github.io", "gitlab.io", "bitbucket.io",
        "pages.dev", "workers.dev", "vercel.app", "netlify.app", "herokuapp.com", "fly.dev", "onrender.com",
        "web.app", "firebaseapp.com", "appspot.com", "cloudfront.net", "amazonaws.com", "s3.amazonaws.com",
        "storage.googleapis.com", "blogspot.com", "wordpress.com", "wixsite.com", "tumblr.com", "webflow.io",
        "squarespace.com", "notion.site", "replit.app", "repl.co", "railway.app", "supabase.co", "ngrok.io",
        "ngrok-free.app",
        "trycloudflare.com", "surge.sh", "glitch.me", "deno.dev", "koyeb.app", "b-cdn.net", "r2.dev",
        "pythonanywhere.com",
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
        if host.utf8.last != UInt8(ascii: "."),
            host.utf8.allSatisfy({ (0x61...0x7A).contains($0) || (0x2D...0x39).contains($0) })
        {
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
