import Foundation
import UniformTypeIdentifiers
import WebKit

struct BrowserNavigationResponseIntent: Equatable, Sendable {
    // MARK: - Static Variables

    static let display = Self(policy: .allow)
    static let download = Self(policy: .download)

    private static let pageMIMETypes: Set<String> = ["text/html", "application/xhtml+xml"]
    /// The HTTP statuses whose responses carry no body to save.
    private static let bodilessStatuses: Set<Int> = [204, 205, 304]

    // MARK: - Variables

    let policy: WKNavigationResponsePolicy

    // MARK: - Initializers

    private init(policy: WKNavigationResponsePolicy) {
        self.policy = policy
    }

    // MARK: - Actions - Classification

    /// A response downloads when its server sends an attachment, or when it
    /// brings a file WebKit cannot show. A web page, an HTTP error response,
    /// or an empty response never downloads without an explicit attachment.
    static func classify(
        canShowMIMEType: Bool,
        response: URLResponse?,
        isForMainFrame: Bool = true
    ) -> BrowserNavigationResponseIntent {
        if requestsDownload(response) {
            return isEmptyHTTPError(response) ? .display : .download
        }
        if canShowMIMEType || isPage(response) || hasNoBody(response) || isHTTPError(response) { return .display }
        return isForMainFrame || namesFile(response) ? .download : .display
    }

    /// Whether `response` brings a web page to show rather than a file to keep.
    static func bringsPage(_ response: URLResponse) -> Bool {
        isPage(response) && !requestsDownload(response)
    }

    private static func isPage(_ response: URLResponse?) -> Bool {
        guard let mimeType = response?.mimeType else { return false }
        return pageMIMETypes.contains(mimeType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static func hasNoBody(_ response: URLResponse?) -> Bool {
        if let response = response as? HTTPURLResponse, bodilessStatuses.contains(response.statusCode) {
            return true
        }
        return response?.expectedContentLength == 0
    }

    private static func isHTTPError(_ response: URLResponse?) -> Bool {
        guard let response = response as? HTTPURLResponse else { return false }
        return response.statusCode >= 400
    }

    private static func isEmptyHTTPError(_ response: URLResponse?) -> Bool {
        isHTTPError(response) && response?.expectedContentLength == 0
    }

    /// Whether an embedded frame's response is a file. WebKit calls a response
    /// binary when its server names no type, as an empty beacon does, so only
    /// a stated type counts, and not on something named as a page.
    private static func namesFile(_ response: URLResponse?) -> Bool {
        guard let response else { return false }
        if let response = response as? HTTPURLResponse,
            response.value(forHTTPHeaderField: "Content-Type").nonEmpty == nil
        {
            return false
        }
        let name = (response.suggestedFilename ?? "") as NSString
        return UTType(filenameExtension: name.pathExtension)?.conforms(to: .html) != true
    }

    static func requestsDownload(_ response: URLResponse?) -> Bool {
        guard let response = response as? HTTPURLResponse,
            let disposition = response.value(
                forHTTPHeaderField: "Content-Disposition"
            )
        else {
            return false
        }
        let directive =
            disposition
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return directive == "attachment"
    }
}

struct BrowserDirectMediaNavigation: Equatable {
    enum Kind: String, Equatable {
        case audio
        case video
    }

    let url: URL
    let kind: Kind
    let mimeType: String

    var request: URLRequest {
        URLRequest(url: url)
    }

    var responseHTML: String {
        let source = Self.escapeHTML(url.absoluteString)
        let reportedType = Self.escapeHTML(mimeType)
        let titleSource = url.lastPathComponent.removingPercentEncoding
        let title = Self.escapeHTML(
            titleSource.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Media")
        )
        let element = kind.rawValue
        let playerLabel = Self.escapeHTML(String(localized: "Media player"))
        let failureTitle = Self.escapeHTML(String(localized: "This media file couldn’t be played."))
        let failureDetail = Self.escapeHTML(
            String(
                localized:
                    "The server reported \(mimeType), but Ohm couldn’t decode the file. You can try downloading it instead."
            )
        ).replacingOccurrences(of: reportedType, with: "<strong>\(reportedType)</strong>")
        let download = Self.escapeHTML(String(localized: "Download media"))
        // The language the page's text was localized into.
        let language = Self.escapeHTML(Bundle.main.preferredLocalizations.first ?? "en")
        return """
            <!doctype html>
            <html lang="\(language)">
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
              <meta name="color-scheme" content="dark">
              <title>\(title)</title>
              <style>
                :root { color-scheme: dark; font-family: system-ui, sans-serif; }
                * { box-sizing: border-box; }
                html, body { width: 100%; height: 100%; margin: 0; background: #000; }
                body { display: grid; place-items: center; color: #fff; }
                \(element) { display: block; width: 100%; height: 100%; object-fit: contain; }
                audio { height: 4rem; max-width: 44rem; }
                [hidden] { display: none !important; }
                #failure { max-width: 34rem; padding: 2rem; text-align: center; }
                #failure h1 { margin: 0 0 .75rem; font-size: 1.35rem; }
                #failure p { margin: 0 0 1.25rem; color: #c7c7cc; line-height: 1.45; }
                #failure a { color: #6eb4ff; }
              </style>
            </head>
            <body>
              <\(element) controls autoplay playsinline preload="metadata" aria-label="\(playerLabel)">
                <source src="\(source)" type="\(reportedType)">
              </\(element)>
              <section id="failure" role="alert" hidden>
                <h1>\(failureTitle)</h1>
                <p>\(failureDetail)</p>
                <a href="\(source)" download>\(download)</a>
              </section>
              <script>
                const media = document.querySelector("\(element)");
                media.addEventListener("error", () => {
                  media.hidden = true;
                  document.querySelector("#failure").hidden = false;
                }, { once: true });
              </script>
            </body>
            </html>
            """
    }

    static func classify(
        canShowMIMEType: Bool,
        isForMainFrame: Bool,
        response: URLResponse?
    ) -> BrowserDirectMediaNavigation? {
        guard canShowMIMEType,
            isForMainFrame,
            BrowserNavigationResponseIntent.classify(
                canShowMIMEType: canShowMIMEType,
                response: response
            ) == .display,
            let url = response?.url, url.webScheme != nil,
            let mimeType = response?.mimeType?.lowercased()
        else {
            return nil
        }

        let kind: Kind
        if mimeType.hasPrefix("video/") {
            kind = .video
        } else if mimeType.hasPrefix("audio/") {
            kind = .audio
        } else {
            return nil
        }
        return BrowserDirectMediaNavigation(
            url: url,
            kind: kind,
            mimeType: mimeType
        )
    }

    private static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
