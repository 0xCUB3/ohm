import Foundation
import OhmPageProbe
#if canImport(PDFKit)
import PDFKit
#endif

/// Fast, SSRF-safe parallel HTTP/2 fetcher for public web pages, sitemaps, XML/RSS/Atom feeds,
/// JSON/CSV APIs, and PDFs (native PDFKit extraction + optional multi-term `grep` across every page)
/// without spawning WebKit renderer processes.
public enum BrowserFetchService {
    public struct FetchedPage: Sendable, Codable {
        public let url: String
        public let finalURL: String
        public let status: Int
        public let contentType: String
        public let title: String
        public let text: String
        public let links: [AgentPageLink]
        public let truncated: Bool
        public let error: String?
    }

    private static let sharedSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 18
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15",
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.9,application/pdf;q=0.8,*/*;q=0.7",
            "Accept-Language": "en-US,en;q=0.9"
        ]
        return URLSession(configuration: cfg)
    }()

    public static func fetchMany(
        urls: [String],
        maxChars: Int = 12_000,
        maxLinks: Int = 40,
        grep: String? = nil
    ) async -> [FetchedPage] {
        let capped = Array(urls.prefix(10))
        return await capped.concurrentMap { raw in
            await fetchOne(rawURL: raw, maxChars: maxChars, maxLinks: maxLinks, grep: grep)
        }
    }

    private static func parseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Always check strict URL(string:encodingInvalidCharacters: false) first!
        // Foundation's default URL(string:) auto-encodes invalid chars AND silently double-encodes existing %XX escapes!
        if let strict = URL(string: trimmed, encodingInvalidCharacters: false) { return strict }
        let sanitized = trimmed
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "[", with: "%5B")
            .replacingOccurrences(of: "]", with: "%5D")
            .replacingOccurrences(of: "{", with: "%7B")
            .replacingOccurrences(of: "}", with: "%7D")
            .replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
        return URL(string: sanitized, encodingInvalidCharacters: false) ?? URL(string: sanitized)
    }

    public static func fetchOne(
        rawURL: String,
        maxChars: Int = 12_000,
        maxLinks: Int = 40,
        grep: String? = nil
    ) async -> FetchedPage {
        guard let url = parseURL(rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return FetchedPage(url: rawURL, finalURL: rawURL, status: 0, contentType: "", title: "", text: "", links: [], truncated: false, error: "Invalid http/https URL")
        }
        let isLocal = AgentToolDispatcher.isLocalDevelopmentURL(url)
        if !isLocal && !WatchProbe.isTargetURLAllowed(initialURL: url, candidateURL: url) {
            return FetchedPage(url: rawURL, finalURL: rawURL, status: 0, contentType: "", title: "", text: "", links: [], truncated: false, error: "Blocked private or disallowed host")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12

        do {
            let (data, response) = try await sharedSession.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            let finalURL = http?.url ?? url
            if !isLocal && !WatchProbe.isTargetURLAllowed(initialURL: url, candidateURL: finalURL) {
                return FetchedPage(url: rawURL, finalURL: finalURL.absoluteString, status: status, contentType: "", title: "", text: "", links: [], truncated: false, error: "Blocked redirect to disallowed host")
            }
            let contentType = (http?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let budget = max(1_000, min(maxChars, 32_000))
            let linkCap = max(5, min(maxLinks, 120))
            let grepTerms = parseGrepTerms(grep)

            if status >= 400 {
                let rawErr = String(decoding: data.prefix(800), as: UTF8.self)
                return FetchedPage(
                    url: rawURL, finalURL: finalURL.absoluteString, status: status,
                    contentType: contentType, title: "",
                    text: rawErr,
                    links: [], truncated: data.count > 800,
                    error: "HTTP \(status)"
                )
            }

            // Native zero-tab PDF text extraction (arXiv papers, SEC filings, FAA/EASA ADs, BLS reports).
            if contentType.contains("application/pdf") || rawURL.lowercased().hasSuffix(".pdf") || data.starts(with: Data("%PDF-".utf8)) {
                return extractPDF(data: data, rawURL: rawURL, finalURL: finalURL.absoluteString, status: status, contentType: contentType, budget: budget, grepTerms: grepTerms)
            }

            let boundedData = data.count > 768_000 ? data.prefix(768_000) : data
            let rawText = String(decoding: boundedData, as: UTF8.self)

            if contentType.contains("json") || contentType.contains("text/plain") || contentType.contains("csv") {
                let finalBody = applyGrepIfNeeded(rawText, terms: grepTerms, budget: budget)
                return FetchedPage(
                    url: rawURL, finalURL: finalURL.absoluteString, status: status,
                    contentType: contentType, title: "",
                    text: finalBody.text,
                    links: [], truncated: finalBody.truncated, error: nil
                )
            }

            if contentType.contains("xml") || rawURL.lowercased().hasSuffix(".xml")
                || rawText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<?xml")
            {
                let (title, body, links, trunc) = extractXML(rawText, budget: budget, linkCap: linkCap, grepTerms: grepTerms)
                return FetchedPage(
                    url: rawURL, finalURL: finalURL.absoluteString, status: status,
                    contentType: contentType, title: title, text: body,
                    links: links, truncated: trunc, error: nil
                )
            }

            let (title, body, links, trunc) = extractHTML(rawText, baseURL: finalURL, budget: budget, linkCap: linkCap, grepTerms: grepTerms)
            return FetchedPage(
                url: rawURL, finalURL: finalURL.absoluteString, status: status,
                contentType: contentType, title: title, text: body,
                links: links, truncated: trunc, error: nil
            )
        } catch {
            return FetchedPage(
                url: rawURL, finalURL: rawURL, status: 0, contentType: "", title: "",
                text: "", links: [], truncated: false,
                error: error.localizedDescription
            )
        }
    }

    private static func parseGrepTerms(_ grep: String?) -> [String] {
        guard let grep, !grep.isEmpty else { return [] }
        return grep
            .split(separator: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private static func applyGrepIfNeeded(_ text: String, terms: [String], budget: Int) -> (text: String, truncated: Bool) {
        guard !terms.isEmpty else {
            let trunc = text.count > budget
            return (trunc ? String(text.prefix(budget)) + "…" : text, trunc)
        }
        let lines = text.components(separatedBy: .newlines)
        var out = ""
        let introBudget = min(1500, budget / 4)
        let intro = String(text.prefix(introBudget))
        out += intro
        out += "\n\n=== GREP MATCHES (\(terms.joined(separator: " | "))) ===\n"
        var hitCount = 0
        var truncated = false
        for (i, line) in lines.enumerated() {
            let lower = line.lowercased()
            if terms.contains(where: { lower.contains($0) }) {
                let start = max(0, i - 1)
                let end = min(lines.count - 1, i + 1)
                let snippet = lines[start...end].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let entry = "[\(i + 1)] \(snippet)\n"
                if out.count + entry.count > budget {
                    truncated = true
                    break
                }
                out += entry
                hitCount += 1
            }
        }
        if hitCount == 0 {
            out += "(no matching lines)\n"
        }
        return (out, truncated)
    }

    private static func extractPDF(
        data: Data,
        rawURL: String,
        finalURL: String,
        status: Int,
        contentType: String,
        budget: Int,
        grepTerms: [String]
    ) -> FetchedPage {
        #if canImport(PDFKit)
        let cappedData = data.count > 12_000_000 ? data.prefix(12_000_000) : data
        guard let doc = PDFDocument(data: Data(cappedData)) else {
            return FetchedPage(url: rawURL, finalURL: finalURL, status: status, contentType: contentType, title: "", text: "", links: [], truncated: false, error: "Could not parse PDF")
        }
        let pageCount = doc.pageCount
        let docTitle = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var out = "PDF (\(pageCount) pages)\n"
        var truncated = false

        if !grepTerms.isEmpty {
            // Always include Page 1 header/abstract, then scan EVERY page for grep matches!
            if let p0 = doc.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) {
                let clean0 = p0.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                out += "\n--- Page 1 (intro) ---\n" + String(clean0.prefix(min(2200, budget / 3)))
            }
            out += "\n\n=== PDF MATCHES (\(grepTerms.joined(separator: " | "))) ===\n"
            for i in 0..<pageCount {
                guard let pageText = doc.page(at: i)?.string, !pageText.isEmpty else { continue }
                let lines = pageText.components(separatedBy: .newlines)
                for (li, line) in lines.enumerated() {
                    let lower = line.lowercased()
                    if grepTerms.contains(where: { lower.contains($0) }) {
                        let s = max(0, li - 1)
                        let e = min(lines.count - 1, li + 2)
                        let ctx = lines[s...e].joined(separator: " ")
                            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        let entry = "[p.\(i + 1)] \(ctx)\n"
                        if out.count + entry.count > budget {
                            truncated = true
                            break
                        }
                        out += entry
                    }
                }
                if truncated { break }
            }
        } else {
            for i in 0..<pageCount {
                guard let pageText = doc.page(at: i)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !pageText.isEmpty else { continue }
                let cleanPage = pageText
                    .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
                    .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
                let chunk = "\n--- Page \(i + 1) ---\n" + cleanPage
                if out.count + chunk.count > budget {
                    let rem = max(0, budget - out.count - 1)
                    if rem > 40 {
                        out += String(chunk.prefix(rem)) + "…"
                    }
                    truncated = true
                    break
                }
                out += chunk
            }
        }
        return FetchedPage(
            url: rawURL, finalURL: finalURL, status: status, contentType: contentType,
            title: docTitle.isEmpty ? (URL(string: finalURL)?.lastPathComponent ?? "PDF") : docTitle,
            text: out, links: [], truncated: truncated, error: nil
        )
        #else
        return FetchedPage(url: rawURL, finalURL: finalURL, status: status, contentType: contentType, title: "", text: "", links: [], truncated: false, error: "PDF extraction unavailable on this platform")
        #endif
    }

    private static func extractXML(_ xml: String, budget: Int, linkCap: Int, grepTerms: [String]) -> (String, String, [AgentPageLink], Bool) {
        let rootTag = firstCapture(xml, pattern: #"<([A-Za-z_][A-Za-z0-9_.:-]*)\b(?![?!])"#) ?? "xml"
        var links: [AgentPageLink] = []
        var seen: Set<String> = []
        if let locRx = try? NSRegularExpression(pattern: #"<loc>\s*([^<\s]+)\s*</loc>"#, options: .caseInsensitive) {
            let ns = xml as NSString
            let matches = locRx.matches(in: xml, range: NSRange(location: 0, length: ns.length))
            for m in matches {
                if links.count >= linkCap { break }
                let u = decodeEntities(ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines))
                if !grepTerms.isEmpty && !grepTerms.contains(where: { u.lowercased().contains($0) }) { continue }
                if seen.insert(u).inserted {
                    links.append(AgentPageLink(text: URL(string: u)?.lastPathComponent ?? u, url: u))
                }
            }
        }
        let latestLastmod = allCaptures(xml, pattern: #"<lastmod>\s*([^<\s]+)\s*</lastmod>"#, limit: 50).max()
        let xmlTitle = firstCapture(xml, pattern: #"<title[^>]*>([\s\S]*?)</title>"#) ?? ""
        let resolvedTitle = xmlTitle.isEmpty ? "<\(rootTag)>" : decodeEntities(xmlTitle)

        let isFeed = xml.contains("<entry>") || xml.contains("<item>")
        let body: String
        if isFeed {
            body = "XML <\(rootTag)>:\n" + stripTags(xml)
        } else if !links.isEmpty {
            let totalLocs = (try? NSRegularExpression(pattern: #"<loc>"#, options: .caseInsensitive))?.numberOfMatches(
                in: xml, range: NSRange(location: 0, length: (xml as NSString).length)
            ) ?? links.count
            let modNote = latestLastmod.map { ", latest lastmod: \($0)" } ?? ""
            let preview = links.prefix(linkCap).map(\.url).joined(separator: "\n")
            body = "XML <\(rootTag)> (\(totalLocs) <loc> entries\(modNote)):\n" + preview
        } else {
            body = "XML <\(rootTag)>:\n" + xml
        }
        let res = applyGrepIfNeeded(body, terms: isFeed ? grepTerms : [], budget: budget)
        return (resolvedTitle, res.text, links, res.truncated)
    }

    private static func extractHTML(_ html: String, baseURL: URL, budget: Int, linkCap: Int, grepTerms: [String]) -> (String, String, [AgentPageLink], Bool) {
        let title = decodeEntities(firstCapture(html, pattern: #"<title[^>]*>([\s\S]*?)</title>"#) ?? "")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var links: [AgentPageLink] = []
        var seen: Set<String> = []
        if let aRx = try? NSRegularExpression(pattern: #"<a\b[^>]*\bhref\s*=\s*["']([^"'#][^"']*)["'][^>]*>([\s\S]*?)</a>"#, options: .caseInsensitive) {
            let ns = html as NSString
            let matches = aRx.matches(in: html, range: NSRange(location: 0, length: min(ns.length, 300_000)))
            for m in matches {
                if links.count >= linkCap { break }
                let rawHref = decodeEntities(ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines))
                if rawHref.lowercased().hasPrefix("javascript:") || rawHref.lowercased().hasPrefix("mailto:") || rawHref.lowercased().hasPrefix("otpauth:") {
                    continue
                }
                guard let resolved = URL(string: rawHref, relativeTo: baseURL)?.absoluteURL.absoluteString else { continue }
                let label = stripTags(ns.substring(with: m.range(at: 2))).trimmingCharacters(in: .whitespacesAndNewlines)
                if label.count < 2 { continue }
                if seen.insert(resolved).inserted {
                    links.append(AgentPageLink(text: String(label.prefix(120)), url: resolved))
                }
            }
        }

        var cleaned = html
        // Strip non-content chrome (scripts, styles, nav, header, footer, aside) so real article/table content starts at char 0!
        for pat in [
            #"<script\b[^>]*>[\s\S]*?</script>"#,
            #"<style\b[^>]*>[\s\S]*?</style>"#,
            #"<noscript\b[^>]*>[\s\S]*?</noscript>"#,
            #"<svg\b[^>]*>[\s\S]*?</svg>"#,
            #"<nav\b[^>]*>[\s\S]*?</nav>"#,
            #"<header\b[^>]*>[\s\S]*?</header>"#,
            #"<footer\b[^>]*>[\s\S]*?</footer>"#,
            #"<!--[\s\S]*?-->"#
        ] {
            cleaned = cleaned.replacingOccurrences(of: pat, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        // Prefer <main> or <article> body when it holds substantial content (>= 250 chars after tag strip).
        for mainPat in [#"<main\b[^>]*>([\s\S]*?)</main>"#, #"<article\b[^>]*>([\s\S]*?)</article>"#] {
            if let rx = try? NSRegularExpression(pattern: mainPat, options: .caseInsensitive) {
                let ns = cleaned as NSString
                if let m = rx.firstMatch(in: cleaned, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 {
                    let candidate = ns.substring(with: m.range(at: 1))
                    if stripTags(candidate).count >= 250 {
                        cleaned = candidate
                        break
                    }
                }
            }
        }
        cleaned = cleaned.replacingOccurrences(
            of: #"</?(?:p|div|li|tr|h[1-6]|br|section|article|header|main|blockquote|pre|dt|dd)\b[^>]*>"#,
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        let text = stripTags(cleaned)
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        let res = applyGrepIfNeeded(text, terms: grepTerms, budget: budget)
        return (title, res.text, links, res.truncated)
    }

    private static func firstCapture(_ text: String, pattern: String) -> String? {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = text as NSString
        guard let m = rx.firstMatch(in: text, range: NSRange(location: 0, length: min(ns.length, 100_000))),
              m.numberOfRanges > 1
        else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func allCaptures(_ text: String, pattern: String, limit: Int) -> [String] {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        let ns = text as NSString
        let matches = rx.matches(in: text, range: NSRange(location: 0, length: min(ns.length, 200_000)))
        return matches.prefix(limit).map { ns.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func stripTags(_ s: String) -> String {
        decodeEntities(s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression))
            .replacingOccurrences(of: #"[ \t\r]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Parallel Zero-Tab Web Search (DDG Lite + optional parallel fetchTop)

    public struct SearchHit: Sendable, Codable {
        public let title: String
        public let url: String
        public let snippet: String
    }

    public struct SearchResponse: Sendable, Codable {
        public let query: String
        public let hits: [SearchHit]
        public let fetched: [FetchedPage]?
        public let error: String?
    }

    public static func searchMany(
        queries: [String],
        limit: Int = 8,
        fetchTop: Int = 0,
        grep: String? = nil,
        maxChars: Int = 6_000
    ) async -> [SearchResponse] {
        let capped = Array(queries.prefix(5))
        return await capped.concurrentMap { q in
            await searchOne(query: q, limit: limit, fetchTop: fetchTop, grep: grep, maxChars: maxChars)
        }
    }

    public static func searchOne(
        query: String,
        limit: Int = 8,
        fetchTop: Int = 0,
        grep: String? = nil,
        maxChars: Int = 6_000
    ) async -> SearchResponse {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let endpoint = URL(string: "https://lite.duckduckgo.com/lite/") else {
            return SearchResponse(query: query, hits: [], fetched: nil, error: "Empty query")
        }
        var comps = URLComponents()
        comps.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        let formBody = comps.percentEncodedQuery ?? ""

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(formBody.utf8)

        do {
            let (data, response) = try await sharedSession.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard status == 200 else {
                return SearchResponse(query: trimmed, hits: [], fetched: nil, error: "Search HTTP \(status)")
            }
            let html = String(decoding: data.prefix(250_000), as: UTF8.self)
            let hits = parseDDGLite(html: html, limit: max(1, min(limit, 15)))
            let fetchCount = max(0, min(fetchTop, min(4, hits.count)))
            let fetched: [FetchedPage]?
            if fetchCount > 0 {
                let topURLs = hits.prefix(fetchCount).map { $0.url }
                fetched = await fetchMany(urls: topURLs, maxChars: maxChars, maxLinks: 12, grep: grep)
            } else {
                fetched = nil
            }
            return SearchResponse(query: trimmed, hits: hits, fetched: fetched, error: nil)
        } catch {
            return SearchResponse(query: trimmed, hits: [], fetched: nil, error: error.localizedDescription)
        }
    }

    private static func parseDDGLite(html: String, limit: Int) -> [SearchHit] {
        guard let aRx = try? NSRegularExpression(pattern: #"<a\b[^>]*result-link[^>]*>[\s\S]*?</a>"#, options: .caseInsensitive),
              let hrefRx = try? NSRegularExpression(pattern: #"href=["']([^"']+)["']"#, options: .caseInsensitive),
              let snipRx = try? NSRegularExpression(pattern: #"<td\b[^>]*result-snippet[^>]*>([\s\S]*?)</td>"#, options: .caseInsensitive)
        else { return [] }
        let ns = html as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let anchors = aRx.matches(in: html, range: fullRange)
        let snips = snipRx.matches(in: html, range: fullRange)
        var out: [SearchHit] = []
        var seen: Set<String> = []
        for (i, am) in anchors.enumerated() {
            if out.count >= limit { break }
            let aStr = ns.substring(with: am.range)
            let aNS = aStr as NSString
            guard let hm = hrefRx.firstMatch(in: aStr, range: NSRange(location: 0, length: aNS.length)) else { continue }
            var u = decodeEntities(aNS.substring(with: hm.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines))
            if let r = u.range(of: "uddg=") {
                let rest = String(u[r.upperBound...])
                let rawTarget = rest.split(separator: "&", maxSplits: 1).first.map(String.init) ?? rest
                if let decoded = rawTarget.removingPercentEncoding { u = decoded }
            } else if u.hasPrefix("//") {
                u = "https:" + u
            }
            guard u.hasPrefix("http://") || u.hasPrefix("https://") else { continue }
            // Filter out sponsored DDG ad click-trackers (duckduckgo.com/y.js, ad_domain=, help pages)
            let lowerU = u.lowercased()
            if lowerU.contains("duckduckgo.com/y.js")
                || lowerU.contains("ad_domain=")
                || lowerU.contains("duckduckgo.com/duckduckgo-help-pages")
                || URL(string: u)?.host?.lowercased().hasSuffix("duckduckgo.com") == true
            {
                continue
            }
            guard seen.insert(u).inserted else { continue }
            let title = stripTags(aStr).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = i < snips.count
                ? stripTags(ns.substring(with: snips[i].range(at: 1))).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            out.append(SearchHit(title: title, url: u, snippet: snippet))
        }
        return out
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
