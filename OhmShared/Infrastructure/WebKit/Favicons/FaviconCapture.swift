import Foundation
import WebKit

// MARK: - Types

struct BrowserFaviconDiscovery: Equatable, Sendable {
    let iconURLs: [URL]
    let manifestURLs: [URL]
    let userAgent: String?
}

@MainActor
enum BrowserFaviconCapture {
    // MARK: - Types

    private struct IconCandidate {
        let url: URL
        let priority: Int
        let maximumSize: Int
        let documentOrder: Int
    }

    // MARK: - Static Variables

    nonisolated static let maximumByteCount = 128 * 1_024
    private static let maximumRasterizedPixelSize = 512

    // MARK: - Actions

    static func capture(from webView: WKWebView) async -> Data? {
        guard let pageURL = webView.url, isHTTPFamily(pageURL), !Task.isCancelled else { return nil }
        func isCurrent() -> Bool { webView.url == pageURL && !Task.isCancelled }

        let value = try? await webView.callAsyncJavaScript(
            script, arguments: [:], in: nil, contentWorld: .defaultClient)
        let discovered = discovery(from: value, pageURL: pageURL)
        guard isCurrent() else { return nil }

        var manifestIcons: [URL] = []
        for manifestURL in discovered.manifestURLs {
            guard
                let manifest = await downloadResource(
                    manifestURL, in: webView, pageURL: pageURL, userAgent: discovered.userAgent,
                    maximumByteCount: 1_024 * 1_024, accept: BrowserFaviconResourceLoader.manifestAccept)
            else { continue }
            guard isCurrent() else { return nil }
            manifestIcons += manifestIconURLs(from: manifest.data, manifestURL: manifest.url)
        }

        let candidates = prioritizedCandidateURLs(
            discoveredIconURLs: discovered.iconURLs, manifestIconURLs: manifestIcons,
            fallbackURL: URL(string: "/favicon.ico", relativeTo: pageURL)?.absoluteURL)
        var visited: Set<URL> = []
        for candidate in candidates where visited.insert(candidate).inserted {
            guard isCurrent() else { return nil }
            let fetched = await fetchCandidate(
                candidate, in: webView, pageURL: pageURL, userAgent: discovered.userAgent)
            guard isCurrent() else { return nil }
            if let fetched,
                let data = await renderableCandidateData(fetched.data, mimeType: fetched.mimeType, in: webView)
            {
                return isCurrent() ? data : nil
            }
        }
        return nil
    }

    private static func fetchCandidate(
        _ candidate: URL, in webView: WKWebView, pageURL: URL, userAgent: String?
    ) async -> (data: Data, mimeType: String?)? {
        if let data = decodeDataURL(candidate.absoluteString) {
            return (data, dataURLMIMEType(candidate.absoluteString))
        }
        let resource = await downloadResource(
            candidate, in: webView, pageURL: pageURL, userAgent: userAgent,
            maximumByteCount: maximumByteCount, accept: BrowserFaviconResourceLoader.iconAccept)
        guard let resource, resource.isImage else { return nil }
        return (resource.data, resource.mimeType)
    }

    static func discovery(from value: Any?, pageURL: URL) -> BrowserFaviconDiscovery {
        guard let result = value as? [String: Any] else {
            return BrowserFaviconDiscovery(iconURLs: [], manifestURLs: [], userAgent: nil)
        }
        return BrowserFaviconDiscovery(
            iconURLs: resolvedIconURLs(result["icons"], relativeTo: pageURL),
            manifestURLs: resolvedURLs(result["manifests"], relativeTo: pageURL),
            userAgent: normalizedUserAgent(result["userAgent"] as? String))
    }

    static func decodeDataURL(_ value: String) -> Data? {
        guard value.starts(with: "data:image/"), let separator = value.firstIndex(of: ","),
            value[..<separator].hasSuffix(";base64")
        else { return nil }
        let payload = value[value.index(after: separator)...]
        guard payload.utf8.count <= ((maximumByteCount * 4 / 3) + 8),
            let data = Data(base64Encoded: String(payload)), !data.isEmpty, data.count <= maximumByteCount
        else { return nil }
        return data
    }

    nonisolated static func downloadCandidate(
        _ iconURL: URL, userAgent: String? = nil, session: URLSession? = nil
    ) async -> Data? {
        let resource = await BrowserFaviconResourceLoader.download(
            iconURL, maximumByteCount: maximumByteCount, accept: BrowserFaviconResourceLoader.iconAccept,
            userAgent: userAgent, session: session)
        return resource?.isImage == true ? resource?.data : nil
    }

    static func rasterizedSVGData(_ data: Data, in webView: WKWebView, maximumPixelSize: Int = 128) async -> Data? {
        guard !data.isEmpty, data.count <= maximumByteCount else { return nil }
        let args: [String: Any] = [
            "svgBase64": data.base64EncodedString(),
            "maximumPixelSize": min(max(1, maximumPixelSize), maximumRasterizedPixelSize),
        ]
        let value = try? await webView.callAsyncJavaScript(
            rasterizeSVGScript, arguments: args, in: nil, contentWorld: .defaultClient)
        return (value as? String).flatMap(decodeDataURL)
    }

    static func manifestIconURLs(from data: Data, manifestURL: URL) -> [URL] {
        guard let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let icons = manifest["icons"] as? [[String: Any]]
        else { return [] }
        return rankedURLs(
            icons.enumerated().compactMap { index, icon -> IconCandidate? in
                guard let source = icon["src"] as? String,
                    let url = URL(string: source, relativeTo: manifestURL)?.absoluteURL, isHTTPFamily(url),
                    // Skip maskable/monochrome installation assets; Web App Manifest defaults purpose to `any`.
                    tokens(icon["purpose"] as? String ?? "any").contains("any")
                else { return nil }
                let sizeTokens = tokens(icon["sizes"] as? String)
                let isScalable =
                    sizeTokens.contains("any") || (icon["type"] as? String)?.lowercased() == "image/svg+xml"
                    || url.pathExtension.lowercased() == "svg"
                return IconCandidate(
                    url: url, priority: isScalable ? 1 : 0, maximumSize: maxSize(in: sizeTokens), documentOrder: index)
            },
            deduplicate: false)
    }

    static func prioritizedCandidateURLs(
        discoveredIconURLs: [URL], manifestIconURLs: [URL], fallbackURL: URL?
    ) -> [URL] {
        var visited: Set<URL> = []
        return (manifestIconURLs + discoveredIconURLs + [fallbackURL].compactMap { $0 })
            .filter { visited.insert($0).inserted }
    }

    private static func downloadResource(
        _ url: URL, in webView: WKWebView, pageURL: URL, userAgent: String?, maximumByteCount: Int, accept: String
    ) async -> BrowserFaviconResourceLoader.Resource? {
        guard isHTTPFamily(url), webView.url == pageURL, !Task.isCancelled else { return nil }
        // Isolated world keeps page scripts from replacing fetch and preserves WebKit cookie/Space scope.
        let args: [String: Any] = [
            "resourceURL": url.absoluteString, "pageURL": pageURL.absoluteString,
            "maximumByteCount": maximumByteCount, "accept": accept,
        ]
        let value = try? await webView.callAsyncJavaScript(
            fetchResourceScript, arguments: args, in: nil, contentWorld: .defaultClient)
        guard webView.url == pageURL, !Task.isCancelled else { return nil }
        if let result = value as? [String: Any], let base64 = result["base64"] as? String,
            base64.utf8.count <= ((maximumByteCount + 2) / 3) * 4, let data = Data(base64Encoded: base64),
            !data.isEmpty, data.count <= maximumByteCount,
            let source = result["url"] as? String, let responseURL = URL(string: source)
        {
            return .init(data: data, mimeType: result["mimeType"] as? String, url: responseURL)
        }
        // Fallback for public CDN icons without CORS; sends neither page URL nor credentials.
        return await BrowserFaviconResourceLoader.download(
            url, maximumByteCount: maximumByteCount, accept: accept, userAgent: userAgent)
    }

    private static func renderableCandidateData(_ data: Data, mimeType: String?, in webView: WKWebView) async -> Data? {
        isSVG(data, mimeType: mimeType) ? await rasterizedSVGData(data, in: webView) : data
    }

    private static func isSVG(_ data: Data, mimeType: String?) -> Bool {
        if mimeType?.lowercased() == "image/svg+xml" { return true }
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}"))
        let prefix = String(data: data.prefix(2_048), encoding: .utf8)?.trimmingCharacters(in: trim).lowercased()
        guard let prefix else { return false }
        return prefix.hasPrefix("<svg") || (prefix.hasPrefix("<?xml") && prefix.contains("<svg"))
    }

    private static func dataURLMIMEType(_ value: String) -> String? {
        guard value.starts(with: "data:"), let separator = value.firstIndex(of: ";") else { return nil }
        return String(value[value.index(value.startIndex, offsetBy: 5)..<separator]).lowercased()
    }

    private static func resolvedURLs(_ value: Any?, relativeTo pageURL: URL) -> [URL] {
        guard let strings = value as? [String] else { return [] }
        var visited: Set<URL> = []
        return strings.compactMap { string in
            guard let url = URL(string: string, relativeTo: pageURL)?.absoluteURL,
                isHTTPFamily(url) || url.urlScheme == .data, visited.insert(url).inserted
            else { return nil }
            return url
        }
    }

    private static func resolvedIconURLs(_ value: Any?, relativeTo pageURL: URL) -> [URL] {
        guard let values = value as? [[String: Any]] else { return resolvedURLs(value, relativeTo: pageURL) }
        let candidates = values.enumerated().compactMap { index, value -> IconCandidate? in
            guard let source = value["url"] as? String,
                let url = URL(string: source, relativeTo: pageURL)?.absoluteURL,
                isHTTPFamily(url) || url.urlScheme == .data
            else { return nil }
            let rels = tokens(value["rel"] as? String)
            let isTouchIcon =
                rels.contains("apple-touch-icon") || rels.contains("apple-touch-icon-precomposed")
            let isBrowserIcon = !isTouchIcon && (rels.contains("icon") || rels.contains("shortcut"))
            return IconCandidate(
                url: url, priority: isBrowserIcon ? 1 : 0,
                maximumSize: maxSize(in: tokens(value["sizes"] as? String)), documentOrder: index)
        }
        return rankedURLs(candidates, deduplicate: true)
    }

    private static func rankedURLs(_ candidates: [IconCandidate], deduplicate: Bool) -> [URL] {
        let sorted = candidates.sorted {
            ($0.priority, $0.maximumSize, -$0.documentOrder) > ($1.priority, $1.maximumSize, -$1.documentOrder)
        }.map(\.url)
        guard deduplicate else { return sorted }
        var visited: Set<URL> = []
        return sorted.filter { visited.insert($0).inserted }
    }

    private static func tokens(_ value: String?) -> Set<String> {
        Set((value ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
    }

    private static func maxSize(in sizeTokens: Set<String>) -> Int {
        sizeTokens.compactMap { Int($0.split(separator: "x").first ?? "") }.max() ?? 0
    }

    private static func isHTTPFamily(_ url: URL?) -> Bool { url?.webScheme != nil }

    private static func normalizedUserAgent(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 1_024, !value.contains("\r"), !value.contains("\n")
        else { return nil }
        return value
    }

    // MARK: - Scripts

    private static let script = #"""
        const links = Array.from(document.querySelectorAll('link[rel][href]'));
        const icons = links
            .map((link) => {
                const rel = (link.rel || '').toLowerCase().split(/\s+/);
                if (!rel.some((token) => token === 'icon' || token === 'shortcut' || token === 'apple-touch-icon' || token === 'apple-touch-icon-precomposed')) {
                    return null;
                }
                return {
                    url: link.href,
                    rel: link.rel || '',
                    sizes: link.sizes?.value || ''
                };
            })
            .filter(Boolean);
        const manifests = Array.from(
            document.querySelectorAll('link[rel~="manifest"][href]')
        ).map((link) => link.href);
        return {
            icons,
            manifests: [...new Set(manifests)],
            userAgent: navigator.userAgent || ''
        };
        """#

    private static let fetchResourceScript = #"""
        if (location.href !== pageURL) return null;
        const target = new URL(resourceURL);
        // Cross-origin public resources use the credential-free native loader.
        if (target.origin !== location.origin || target.username || target.password) return null;
        const controller = new AbortController();
        const timeout = setTimeout(() => controller.abort(), 12000);
        try {
            const response = await fetch(target.href, {
                credentials: 'same-origin',
                referrer: '',
                referrerPolicy: 'no-referrer',
                cache: 'default',
                headers: { Accept: accept },
                signal: controller.signal
            });
            if (!response.ok || !response.body) return null;
            const length = Number(response.headers.get('content-length'));
            if (length > maximumByteCount) return null;
            const reader = response.body.getReader();
            const chunks = [];
            let count = 0;
            while (true) {
                const { done, value } = await reader.read();
                if (done) break;
                count += value.byteLength;
                if (count > maximumByteCount) return null;
                chunks.push(value);
            }
            if (!count) return null;
            let binary = '';
            for (const chunk of chunks) {
                for (let offset = 0; offset < chunk.length; offset += 8192) {
                    binary += String.fromCharCode(...chunk.subarray(offset, offset + 8192));
                }
            }
            return {
                base64: btoa(binary),
                mimeType: (response.headers.get('content-type') || '').split(';')[0].trim().toLowerCase(),
                url: response.url
            };
        } catch {
            return null;
        } finally {
            controller.abort();
            clearTimeout(timeout);
        }
        """#

    private static let rasterizeSVGScript = #"""
        const image = new Image();
        image.src = `data:image/svg+xml;base64,${svgBase64}`;
        await image.decode();
        const sourceWidth = Math.max(1, image.naturalWidth || maximumPixelSize);
        const sourceHeight = Math.max(1, image.naturalHeight || maximumPixelSize);
        const scale = maximumPixelSize / Math.max(sourceWidth, sourceHeight);
        const width = Math.max(1, Math.round(sourceWidth * scale));
        const height = Math.max(1, Math.round(sourceHeight * scale));
        const canvas = document.createElement('canvas');
        canvas.width = width;
        canvas.height = height;
        const context = canvas.getContext('2d');
        if (!context) {
            throw new Error('Canvas 2D context is unavailable');
        }
        context.drawImage(image, 0, 0, width, height);
        return canvas.toDataURL('image/png');
        """#
}
