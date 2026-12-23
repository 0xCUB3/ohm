import Foundation

/// Text a turn read on signed-in pages and in files on this Mac, kept so nothing an agent sends to another site carries it out unseen.
///
/// The ledger holds only what identifies or quotes: email addresses, order, phone and account numbers and codes, and
/// runs of eight words. Prices and dates are left out, and so is anything the person wrote themselves. Sites compare by
/// registrable domain, so `support.google.com` may use what `play.google.com` showed. It cannot see text an agent
/// rewrote in its own words.
public struct SignedInTextLedger: Sendable {
    // MARK: - Static Variables

    private static let minimumNumberLength = 6
    private static let quoteLength = 8
    /// A file's titles are what an agent looks up, so only a longer run of its words is a passage of it.
    private static let fileQuoteLength = 12
    /// Starts the source of what a file on this Mac says, before its name.
    public static let filePrefix = "file:"
    private static let maximumEntriesPerSite = 40_000
    private static let maximumOutgoingLength = 200_000

    // MARK: - Variables

    /// Each site's identifying text, reduced to letters and digits, with how the page wrote it.
    private var identifiersBySite: [String: [String: String]] = [:]
    /// Each source's runs of words.
    private var quotesBySite: [String: Set<String>] = [:]
    /// Addresses the pages themselves link to: following one sends the page's own words, not the agent's.
    private var linkedAddresses: Set<String> = []
    private var personText = ""
    private var personQuotes: Set<String> = []

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    /// Starts a turn with everything the person wrote in the chat, which they may send wherever they like.
    public mutating func begin(personWords: String) {
        self = SignedInTextLedger()
        personText = Self.joined(personWords)
        personQuotes = Self.runs(in: personWords)
    }

    /// Keeps what a signed-in page of `origin` showed.
    public mutating func record(_ text: String, from origin: String, links: [String] = []) {
        keep(text, of: Self.site(origin), quoting: Self.quoteLength, links: links)
    }

    /// Keeps what the file `name` on this Mac says.
    public mutating func record(_ text: String, fromFile name: String, links: [String] = []) {
        keep(text, of: Self.filePrefix + name, quoting: Self.fileQuoteLength, links: links)
    }

    private mutating func keep(_ text: String, of source: String, quoting length: Int, links: [String]) {
        var known = identifiersBySite[source] ?? [:]
        for (joined, shown) in Self.identifiers(in: text) where known.count < Self.maximumEntriesPerSite {
            known[joined] = shown
        }
        identifiersBySite[source] = known
        var quotes = quotesBySite[source] ?? []
        for quote in Self.quotes(in: text, length: length) where quotes.count < Self.maximumEntriesPerSite {
            quotes.insert(quote)
        }
        quotesBySite[source] = quotes
        linkedAddresses.formUnion(links.prefix(2_000))
    }

    /// The first piece of a signed-in page of another site that `text` carries to `origin`, as that page showed it, or
    /// nil when it carries none.
    public func text(carriedBy text: String, to origin: String?) -> (site: String, excerpt: String)? {
        guard !identifiersBySite.isEmpty, !linkedAddresses.contains(text) else { return nil }
        let target = origin.map(Self.site)
        let outgoing = Self.readings(of: String(text.prefix(Self.maximumOutgoingLength)))
        let joined = outgoing.map(Self.joined)
        let quotes = outgoing.reduce(into: Set<String>()) { $0.formUnion(Self.runs(in: $1)) }
        for site in identifiersBySite.keys.sorted() where site != target {
            for (identifier, shown) in identifiersBySite[site] ?? [:]
            where joined.contains(where: { $0.contains(identifier) }) && !personText.contains(identifier) {
                return (site, shown)
            }
            if let quote = quotesBySite[site]?.first(where: { quotes.contains($0) && !personQuotes.contains($0) }) {
                return (site, quote)
            }
        }
        return nil
    }

    // MARK: - Reading Text

    private static func site(_ origin: String) -> String {
        PublicSuffix.etldPlusOne(for: URL(string: origin)?.host ?? origin)
    }

    private static func joined(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The runs of words in `text` that either kind of source is looked for by.
    private static func runs(in text: String) -> Set<String> {
        quotes(in: text, length: quoteLength).union(quotes(in: text, length: fileQuoteLength))
    }

    private static func quotes(in text: String, length: Int) -> Set<String> {
        let words = words(text)
        guard words.count >= length else { return [] }
        return Set((0...(words.count - length)).map { words[$0..<($0 + length)].joined(separator: " ") })
    }

    private static func identifiers(in text: String) -> [String: String] {
        var found: [String: String] = [:]
        var numberRun: [String] = []
        func endRun() {
            let joined = numberRun.joined()
            if numberRun.count > 1, joined.count >= minimumNumberLength + 1 {
                found[joined] = numberRun.joined(separator: " ")
            }
            numberRun.removeAll()
        }
        for raw in text.split(whereSeparator: { $0.isWhitespace || $0 == "|" }) {
            let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"'“”‘’()[]{}<>*#"))
            let joined = joined(token)
            if !token.isEmpty, token.allSatisfy({ $0.isNumber || "-+().".contains($0) }), !isPriceOrDate(token) {
                numberRun.append(joined)
            } else {
                endRun()
            }
            let isAddress = token.contains("@") && token.contains(".") && joined.count >= minimumNumberLength
            let digits = joined.count(where: \.isNumber)
            let isNumber = joined.count >= minimumNumberLength && digits >= 4 && !isPriceOrDate(token)
            if isAddress || isNumber { found[joined] = token }
        }
        endRun()
        return found
    }

    private static func isPriceOrDate(_ token: String) -> Bool {
        // Digits alone are part of a longer number, as in a phone number's groups.
        guard !token.allSatisfy(\.isNumber) else { return false }
        let patterns = [
            #"^[^\d\s]{0,4}\d{1,3}([.,]\d{3})*([.,]\d{1,2})?[^\d\s]{0,4}$"#,
            #"^\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4}(T.*)?$"#, #"^\d{1,2}:\d{2}(:\d{2})?\w*$"#,
        ]
        return patterns.contains { token.range(of: $0, options: .regularExpression) != nil }
    }

    /// `text` as sent, percent-decoded, and with its base64 and hex parts decoded, so a plain encoding hides nothing.
    private static func readings(of text: String) -> [String] {
        let plain = text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text
        var readings = [text, plain]
        for part in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && !"+/_-=%".contains($0) }) {
            let value = String(part).removingPercentEncoding ?? String(part)
            // `=` separates a query's name from its value and also pads base64, so both halves are tried.
            for candidate in [value] + value.split(separator: "=").map(String.init) where candidate.count >= 8 {
                if let decoded = decoded(candidate) { readings.append(decoded) }
            }
        }
        return readings
    }

    private static func decoded(_ value: String) -> String? {
        if value.count.isMultiple(of: 2), value.allSatisfy(\.isHexDigit) {
            var bytes: [UInt8] = []
            var index = value.startIndex
            while index < value.endIndex {
                let next = value.index(index, offsetBy: 2)
                guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            return String(bytes: bytes, encoding: .utf8)
        }
        var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.hasSuffix("=") { base64.removeLast() }
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64).flatMap { String(data: $0, encoding: .utf8) }
    }
}
