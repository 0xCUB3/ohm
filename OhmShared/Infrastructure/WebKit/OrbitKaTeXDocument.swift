import Foundation
import WebKit

/// Offline in-memory `WKURLSchemeHandler` serving bundled KaTeX 0.16.x CSS, JS, and `.woff2`
/// Computer Modern fonts at `orbit-katex://bundle/...` with zero network sockets and zero `file://` CORS issues.
final class OrbitKaTeXSchemeHandler: NSObject, WKURLSchemeHandler {
    // MARK: - Static Variables

    static let scheme = "orbit-katex"

    // MARK: - WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(NSError(domain: "OrbitKaTeX", code: 400))
            return
        }
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let filename = (path as NSString).lastPathComponent
        let name = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension

        let bundle = Bundle.main
        let resourceURL =
            bundle.url(forResource: name, withExtension: ext, subdirectory: "KaTeX/fonts")
            ?? bundle.url(forResource: name, withExtension: ext, subdirectory: "KaTeX")
            ?? bundle.url(forResource: name, withExtension: ext)

        guard let fileURL = resourceURL, let data = try? Data(contentsOf: fileURL) else {
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            urlSchemeTask.didReceive(resp)
            urlSchemeTask.didFinish()
            return
        }

        let mimeType: String =
            switch ext.lowercased() {
            case "css": "text/css; charset=utf-8"
            case "js": "application/javascript; charset=utf-8"
            case "woff2": "font/woff2"
            case "woff": "font/woff"
            case "ttf": "font/ttf"
            default: "application/octet-stream"
            }

        let headers: [String: String] = [
            "Content-Type": mimeType,
            "Content-Length": "\(data.count)",
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "public, max-age=31536000",
        ]
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

/// Shared 1-slot warm pool for KaTeX `WKWebView` instances. Starts empty (0 WebKit helpers at launch)
/// and recycles a `WKWebView` only after a KaTeX view has already been used and dismantled.
@MainActor
final class OrbitKaTeXWebViewPool {
    // MARK: - Static Variables

    static let shared = OrbitKaTeXWebViewPool()

    // MARK: - Variables

    private(set) var warmWebView: WKWebView?

    // MARK: - Actions

    static func cacheKey(text: String, fontSize: CGFloat, useSerif: Bool, isDark: Bool) -> String {
        "\(isDark ? "d" : "l")|\(useSerif ? "s" : "n")|\(Int((fontSize * 10).rounded()))|\(text)"
    }

    func acquire() -> WKWebView? {
        let wv = warmWebView
        warmWebView = nil
        return wv
    }

    func recycle(_ webView: WKWebView) {
        guard warmWebView == nil else { return }
        webView.evaluateJavaScript(
            "if (document.getElementById('root')) document.getElementById('root').innerHTML = '';")
        warmWebView = webView
    }
}

/// Shared WebKit coordinator and shell document for offline KaTeX + Markdown rendering.
@MainActor
final class OrbitKaTeXCoordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    // MARK: - Static Variables

    static let heightHandlerName = "orbitHeight"

    // MARK: - Variables

    var text: String
    var fontSize: CGFloat
    var useSerif: Bool
    var isDark: Bool
    var isLoaded = false
    var lastRenderedKey = ""
    weak var webView: WKWebView?

    private let onHeightChange: @MainActor (CGFloat) -> Void
    private let onPainted: @MainActor () -> Void
    private var hasReportedPaint = false

    // MARK: - Initializers

    init(
        text: String,
        fontSize: CGFloat,
        useSerif: Bool,
        isDark: Bool,
        onHeightChange: @escaping @MainActor (CGFloat) -> Void,
        onPainted: @escaping @MainActor () -> Void
    ) {
        self.text = text
        self.fontSize = fontSize
        self.useSerif = useSerif
        self.isDark = isDark
        self.onHeightChange = onHeightChange
        self.onPainted = onPainted
    }

    // MARK: - Actions

    func update(text: String, fontSize: CGFloat, useSerif: Bool, isDark: Bool, in webView: WKWebView) {
        self.text = text
        self.fontSize = fontSize
        self.useSerif = useSerif
        self.isDark = isDark
        pushContent(to: webView)
    }

    func pushContent(to webView: WKWebView, force: Bool = false) {
        guard isLoaded else { return }
        let key = OrbitKaTeXWebViewPool.cacheKey(text: text, fontSize: fontSize, useSerif: useSerif, isDark: isDark)
        guard force || key != lastRenderedKey else { return }
        lastRenderedKey = key
        guard
            let json = OrbitKaTeXDocument.payloadJSON(
                text: text, fontSize: fontSize, useSerif: useSerif, isDark: isDark)
        else { return }
        webView.evaluateJavaScript("window.renderOrbitMarkdown(\(json));")
    }

    func attach(to webView: WKWebView, reused: Bool) {
        self.webView = webView
        if reused {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.heightHandlerName)
            webView.configuration.userContentController.add(self, name: Self.heightHandlerName)
            webView.navigationDelegate = self
            isLoaded = true
            pushContent(to: webView, force: true)
        } else {
            webView.navigationDelegate = self
            webView.loadHTMLString(
                OrbitKaTeXDocument.shellHTML,
                baseURL: URL(string: "\(OrbitKaTeXSchemeHandler.scheme)://bundle/")
            )
        }
    }

    func detach(from webView: WKWebView, recycle: Bool) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.heightHandlerName)
        webView.navigationDelegate = nil
        if recycle, isLoaded {
            OrbitKaTeXWebViewPool.shared.recycle(webView)
        }
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.heightHandlerName,
            let h = (message.body as? NSNumber)?.doubleValue,
            h.isFinite, h > 8
        else { return }
        onHeightChange(ceil(CGFloat(h)))
        if !hasReportedPaint {
            hasReportedPaint = true
            // Allow 2 compositing frames (~40ms) for WebKit's live tile to paint behind the snapshot before swapping.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { [weak self] in
                self?.onPainted()
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoaded = true
        pushContent(to: webView, force: true)
    }
}

enum OrbitKaTeXDocument {
    // MARK: - Static Variables

    static let shellHTML: String = """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <link rel="stylesheet" href="katex.min.css">
        <style>
          :root {
            --ink: rgba(255, 255, 255, 0.92);
            --muted: rgba(255, 255, 255, 0.62);
            --code-bg: rgba(255, 255, 255, 0.08);
            --border: rgba(255, 255, 255, 0.12);
          }
          html, body {
            margin: 0;
            padding: 0;
            background: transparent;
            color: var(--ink);
            -webkit-font-smoothing: antialiased;
            overflow-x: hidden;
            overflow-y: hidden;
          }
          #root {
            font-size: 13.5px;
            line-height: 1.56;
            word-wrap: break-word;
          }
          #root.serif {
            font-family: "New York", Georgia, "Times New Roman", serif;
          }
          #root.sans {
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
          }
          #root p { margin: 0 0 8px 0; }
          #root p:last-child, #root ul:last-child, #root ol:last-child, #root pre:last-child, #root table:last-child, #root .katex-block:last-child { margin-bottom: 0; }
          #root h1, #root h2, #root h3, #root h4 {
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
            font-size: 1.04em;
            font-weight: 600;
            margin: 10px 0 6px 0;
          }
          #root h1:first-child, #root h2:first-child, #root h3:first-child { margin-top: 0; }
          #root ul, #root ol { margin: 4px 0 8px 0; padding-left: 18px; }
          #root li { margin: 2px 0; }
          #root strong { font-weight: 600; }
          #root code {
            font-family: ui-monospace, "SF Mono", Menlo, monospace;
            font-size: 0.88em;
            background: var(--code-bg);
            padding: 1px 4px;
            border-radius: 4px;
          }
          #root pre {
            background: var(--code-bg);
            padding: 9px 11px;
            border-radius: 7px;
            overflow-x: auto;
            margin: 6px 0 8px 0;
          }
          #root .katex-display {
            overflow: visible;
            max-width: 100%;
            padding: 6px 0;
          }
          #root pre code { background: none; padding: 0; font-size: 12px; }
          #root blockquote {
            margin: 6px 0 8px 0;
            padding-left: 10px;
            border-left: 2px solid var(--border);
            color: var(--muted);
          }
          #root table {
            width: 100%;
            border-collapse: collapse;
            margin: 6px 0 8px 0;
            font-size: 0.94em;
          }
          #root th, #root td {
            text-align: left;
            padding: 5px 8px;
            border-bottom: 1px solid var(--border);
          }
          #root th { font-weight: 600; }
          .katex { font-size: 1.04em; }
          .katex-block {
            margin: 8px 0;
            overflow-x: auto;
            overflow-y: visible;
            padding: 4px 0;
          }
          .katex-block .katex-display {
            margin: 0;
          }
        </style>
        <script src="katex.min.js"></script>
        </head>
        <body>
        <div id="root" class="sans"></div>
        <script>
        (function() {
          const root = document.getElementById('root');
          let lastReported = 0;

          function postHeight() {
            const rect = root.getBoundingClientRect();
            const h = Math.ceil(Math.max(root.scrollHeight, rect.height));
            if (h > 0 && Math.abs(h - lastReported) >= 1) {
              lastReported = h;
              try { window.webkit.messageHandlers.orbitHeight.postMessage(h); } catch (_) {}
            }
          }

          function fitWideBlocks() {
            root.querySelectorAll('.katex-block').forEach((block) => {
              const display = block.querySelector('.katex-display');
              const inner = (display && display.querySelector('.katex')) || block.querySelector('.katex');
              if (!inner) return;
              inner.style.transform = '';
              inner.style.transformOrigin = 'left top';
              block.style.height = '';
              if (display) display.style.height = '';
              const avail = block.clientWidth - 2;
              const needed = inner.scrollWidth;
              if (avail > 40 && needed > avail) {
                const s = Math.max(0.70, avail / needed);
                inner.style.display = 'inline-block';
                inner.style.transform = 'scale(' + s.toFixed(3) + ')';
                const scaledH = Math.ceil(inner.getBoundingClientRect().height + 4);
                if (display) {
                  display.style.height = scaledH + 'px';
                } else {
                  block.style.height = scaledH + 'px';
                }
              }
            });
          }

          if (typeof ResizeObserver !== 'undefined') {
            new ResizeObserver(() => { fitWideBlocks(); postHeight(); }).observe(root);
          }
          if (document.fonts && document.fonts.ready) {
            document.fonts.ready.then(() => { lastReported = 0; fitWideBlocks(); postHeight(); });
          }

          function escapeHtml(s) {
            return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
          }

          function renderMath(tex, displayMode) {
            try {
              return katex.renderToString(tex.trim(), {
                displayMode: !!displayMode,
                throwOnError: false,
                strict: false,
                trust: false
              });
            } catch (e) {
              return escapeHtml(tex);
            }
          }

          function looksLikeCurrency(inner) {
            if (!/^[0-9]/.test(inner)) return false;
            if (/[\\\\^_=<>+]/.test(inner)) return false;
            return /[\\s,]/.test(inner);
          }

          function renderInline(raw) {
            const placeholders = [];
            const stash = (html) => {
              const token = '\\uE000' + placeholders.length + '\\uE001';
              placeholders.push(html);
              return token;
            };

            let s = raw.replace(/`([^`]+)`/g, (_, code) => stash('<code>' + escapeHtml(code) + '</code>'));
            s = s.replace(/\\$\\$([\\s\\S]+?)\\$\\$/g, (_, tex) => stash('<div class="katex-block">' + renderMath(tex, true) + '</div>'));
            s = s.replace(/\\\\\\[([\\s\\S]+?)\\\\\\]/g, (_, tex) => stash('<div class="katex-block">' + renderMath(tex, true) + '</div>'));
            s = s.replace(/\\\\\\(([\\s\\S]+?)\\\\\\)/g, (_, tex) => stash(renderMath(tex, false)));
            s = s.replace(/(^|[^\\\\])\\$(?!\\s)([^$\\n]+?)(?<!\\s)\\$/g, (m, lead, tex) => {
              if (looksLikeCurrency(tex)) return m;
              return lead + stash(renderMath(tex, false));
            });

            s = escapeHtml(s);
            s = s.replace(/\\*\\*(.+?)\\*\\*/g, '<strong>$1</strong>');
            s = s.replace(/(^|[^*])\\*([^*\\n]+?)\\*(?!\\*)/g, '$1<em>$2</em>');
            s = s.replace(/\\[([^\\]]+)\\]\\((https?:\\/\\/[^)]+)\\)/g, '<a href="$2" style="color:inherit;text-decoration:underline">$1</a>');
            return s.replace(/\\uE000(\\d+)\\uE001/g, (_, idx) => placeholders[Number(idx)] || '');
          }

          function markdownToHtml(md) {
            const lines = md.replace(/\\r\\n/g, '\\n').split('\\n');
            let out = [];
            let i = 0;

            while (i < lines.length) {
              const line = lines[i];
              const trimmed = line.trim();
              if (!trimmed) { i++; continue; }

              if (trimmed.startsWith('```')) {
                let code = [];
                i++;
                while (i < lines.length && !lines[i].trim().startsWith('```')) {
                  code.push(lines[i]);
                  i++;
                }
                if (i < lines.length) i++;
                out.push('<pre><code>' + escapeHtml(code.join('\\n')) + '</code></pre>');
                continue;
              }

              if (trimmed.startsWith('$$') || trimmed.startsWith('\\\\[') || trimmed.startsWith('\\\\begin{')) {
                const isDollar = trimmed.startsWith('$$');
                const isBracket = trimmed.startsWith('\\\\[');
                if (isDollar && trimmed.length > 4 && trimmed.endsWith('$$')) {
                  out.push('<div class="katex-block">' + renderMath(trimmed.slice(2, -2), true) + '</div>');
                  i++; continue;
                }
                if (isBracket && trimmed.length > 4 && trimmed.endsWith('\\\\]')) {
                  out.push('<div class="katex-block">' + renderMath(trimmed.slice(2, -2), true) + '</div>');
                  i++; continue;
                }
                let buf = [isDollar ? trimmed.slice(2) : (isBracket ? trimmed.slice(2) : trimmed)];
                i++;
                const envMatch = trimmed.match(/^\\\\begin\\{([^}]+)\\}/);
                const endMarker = isDollar ? '$$' : (isBracket ? '\\\\]' : (envMatch ? '\\\\end{' + envMatch[1] + '}' : '$$'));
                while (i < lines.length) {
                  const cur = lines[i].trim();
                  if (cur.endsWith(endMarker)) {
                    buf.push((isDollar || isBracket) ? cur.slice(0, cur.length - endMarker.length) : cur);
                    i++;
                    break;
                  }
                  buf.push(lines[i]);
                  i++;
                }
                out.push('<div class="katex-block">' + renderMath(buf.join('\\n'), true) + '</div>');
                continue;
              }

              const hMatch = trimmed.match(/^(#{1,4})\\s+(.+)$/);
              if (hMatch) {
                const level = hMatch[1].length;
                out.push('<h' + level + '>' + renderInline(hMatch[2]) + '</h' + level + '>');
                i++; continue;
              }

              if (trimmed.includes('|') && i + 1 < lines.length && /^\\|?[\\s:-]+\\|[\\s|:-]+$/.test(lines[i + 1].trim())) {
                const parseRow = (r) => r.trim().replace(/^\\|/, '').replace(/\\|$/, '').split('|').map(c => c.trim());
                const headers = parseRow(trimmed);
                i += 2;
                let bodyRows = [];
                while (i < lines.length && lines[i].trim().includes('|')) {
                  bodyRows.push(parseRow(lines[i]));
                  i++;
                }
                let tbl = '<table><thead><tr>' + headers.map(h => '<th>' + renderInline(h) + '</th>').join('') + '</tr></thead><tbody>';
                tbl += bodyRows.map(r => '<tr>' + r.map(c => '<td>' + renderInline(c) + '</td>').join('') + '</tr>').join('');
                tbl += '</tbody></table>';
                out.push(tbl);
                continue;
              }

              if (/^[-*•]\\s+/.test(trimmed)) {
                let items = [];
                while (i < lines.length && /^[-*•]\\s+/.test(lines[i].trim())) {
                  items.push('<li>' + renderInline(lines[i].trim().replace(/^[-*•]\\s+/, '')) + '</li>');
                  i++;
                }
                out.push('<ul>' + items.join('') + '</ul>');
                continue;
              }

              if (/^\\d+\\.\\s+/.test(trimmed)) {
                const startMatch = trimmed.match(/^(\\d+)\\.\\s+/);
                const startNum = startMatch ? parseInt(startMatch[1], 10) : 1;
                let items = [];
                while (i < lines.length && /^\\d+\\.\\s+/.test(lines[i].trim())) {
                  items.push('<li>' + renderInline(lines[i].trim().replace(/^\\d+\\.\\s+/, '')) + '</li>');
                  i++;
                }
                out.push((startNum > 1 ? '<ol start="' + startNum + '">' : '<ol>') + items.join('') + '</ol>');
                continue;
              }

              if (trimmed.startsWith('>')) {
                let q = [];
                while (i < lines.length && lines[i].trim().startsWith('>')) {
                  q.push(lines[i].trim().replace(/^>\\s?/, ''));
                  i++;
                }
                out.push('<blockquote>' + renderInline(q.join(' ')) + '</blockquote>');
                continue;
              }

              let para = [trimmed];
              i++;
              while (i < lines.length) {
                const next = lines[i].trim();
                if (!next || next.startsWith('```') || next.startsWith('$$') || next.startsWith('\\\\[') ||
                    next.startsWith('\\\\begin{') || /^#{1,4}\\s+/.test(next) || /^[-*•]\\s+/.test(next) ||
                    /^\\d+\\.\\s+/.test(next) || next.startsWith('>')) {
                  break;
                }
                para.push(next);
                i++;
              }
              out.push('<p>' + renderInline(para.join(' ')) + '</p>');
            }
            return out.join('');
          }

          window.renderOrbitMarkdown = function(payload) {
            const dark = !!payload.dark;
            document.documentElement.style.setProperty('--ink', dark ? 'rgba(255,255,255,0.92)' : 'rgba(15,17,22,0.90)');
            document.documentElement.style.setProperty('--muted', dark ? 'rgba(255,255,255,0.62)' : 'rgba(15,17,22,0.58)');
            document.documentElement.style.setProperty('--code-bg', dark ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.05)');
            document.documentElement.style.setProperty('--border', dark ? 'rgba(255,255,255,0.12)' : 'rgba(0,0,0,0.10)');
            root.className = payload.serif ? 'serif' : 'sans';
            root.style.fontSize = (payload.fontSize || 13.5) + 'px';
            root.innerHTML = markdownToHtml(payload.markdown || '');
            lastReported = 0;
            fitWideBlocks();
            postHeight();
            requestAnimationFrame(() => {
              fitWideBlocks();
              postHeight();
              setTimeout(() => { fitWideBlocks(); postHeight(); }, 60);
            });
          };
        })();
        </script>
        </body>
        </html>
        """

    // MARK: - Actions

    @MainActor
    static func makeBaseConfiguration(coordinator: OrbitKaTeXCoordinator) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(OrbitKaTeXSchemeHandler(), forURLScheme: OrbitKaTeXSchemeHandler.scheme)
        config.userContentController.add(coordinator, name: OrbitKaTeXCoordinator.heightHandlerName)
        return config
    }

    static func payloadJSON(text: String, fontSize: CGFloat, useSerif: Bool, isDark: Bool) -> String? {
        let payload: [String: Any] = [
            "markdown": text,
            "dark": isDark,
            "serif": useSerif,
            "fontSize": Double(fontSize),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
