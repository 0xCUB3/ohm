import CoreGraphics
import Foundation
import WebKit

// MARK: - Types

/// What a visual asks the chat for. Each comes from a press the person made.
enum OrbitAskVisualRequest: Equatable, Sendable {
    case open(URL)
    case ask(String)
    case seek(Int)
}

/// Everything a visual is drawn from.
struct OrbitAskVisualDrawing {
    let block: OrbitAskVisualBlock
    let theme: OrbitAskVisualTheme
    /// What the person had changed in it before it was put away.
    var state: OrbitAskVisualState?
    /// Whether times such as 25:01 name moments of a video.
    var hasMoments = false
    /// Whether it fills a sheet and scrolls, rather than sitting in the chat.
    var isFullSize = false
}

/// The controls of a visual as the person left them.
struct OrbitAskVisualState: Codable, Equatable, Sendable {
    let fields: [Field]
    let open: [Bool]
    let shown: [Bool]
    let sorted: [String?]

    enum Field: Codable, Equatable, Sendable {
        case checked(Bool)
        case text(String)

        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            self =
                if let checked = try? value.decode(Bool.self) { .checked(checked) } else {
                    .text(try value.decode(String.self))
                }
        }
        func encode(to encoder: any Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .checked(let checked): try value.encode(checked)
            case .text(let text): try value.encode(text)
            }
        }
    }
}

enum OrbitAskVisualFailure: Error, Equatable {
    /// The visual drew nothing.
    case empty
    /// Ohm can't draw this kind of diagram.
    case diagram
    /// The page that draws it stopped.
    case stopped
}

/// The one page an Ask visual is ever drawn in.
///
/// What a model wrote is untrusted, so the page is built around keeping it in:
/// - It loads one document, Ohm's own, and refuses every other navigation.
/// - Page scripts are off and the policy forbids every request, so only Ohm's
///   script runs, in a content world the visual can't see.
/// - That script parses the visual in a document with no window, where nothing
///   loads, and drops whatever could run, load or navigate before showing it.
/// - Its data store is its own and lives in memory.
/// - What it can ask for is a link, a follow-up or a video's time, each after
///   a press the engine says a person made.
@MainActor
final class OrbitAskVisualDocument: NSObject {
    // MARK: - Types

    private struct Answer: Decodable {
        let height: CGFloat?
        let width: CGFloat?
        let drawing: Bool?
        let failure: String?
    }

    /// One post from the page: its size, or one request.
    private struct Post: Decodable {
        let height: CGFloat?
        let width: CGFloat?
        let open: String?
        let ask: String?
        let seek: Int?
    }

    // MARK: - Static Variables

    static let handlerName = "ohmVisual"

    /// The page before it shows anything.
    private static let shell = html(policy: policy(script: "'none'"), rest: "")

    static let script = resource("visual", "js")
    static let layoutScript = resource("dagre.min", "js")

    // MARK: - Variables

    let webView: OrbitAskVisualWebView
    /// Hears the visual's height each time it changes, with the width it has it at.
    var onSize: (@MainActor (CGSize) -> Void)?
    var onRequest: (@MainActor (OrbitAskVisualRequest) -> Void)?
    /// The page's process went away, so what it showed is gone.
    var onStop: (@MainActor () -> Void)?

    private var shellLoad: WKNavigation?
    private var isLoaded = false
    private var hasLayout = false
    private var waiting: [CheckedContinuation<Void, any Error>] = []

    // MARK: - Initializers

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        webView = OrbitAskVisualWebView(frame: .zero, configuration: configuration)
        super.init()
        configuration.userContentController.add(
            OrbitAskVisualPosts(document: self), contentWorld: .defaultClient, name: Self.handlerName)
        webView.navigationDelegate = self
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        webView.isInspectable = false
        webView.showNothingBehind()
        load()
    }

    // MARK: - Actions - Drawing

    /// Draws `drawing` in place of what was there, answering its size and
    /// whether one SVG is all it holds.
    func draw(_ drawing: OrbitAskVisualDrawing) async throws -> (size: CGSize, isDrawing: Bool) {
        try await loaded()
        webView.scrollsItself = drawing.isFullSize
        var request: [String: Any] = [
            "source": drawing.block.source, "kind": drawing.block.kind == .html ? "html" : drawing.block.kind.name,
            "theme": Self.theme(drawing.theme), "moments": drawing.hasMoments, "full": drawing.isFullSize,
        ]
        if let state = drawing.state, let data = try? JSONEncoder().encode(state),
            let object = try? JSONSerialization.jsonObject(with: data)
        {
            request["state"] = object
        }
        // Only a visual with a diagram or a map pays for what draws it.
        if drawing.block.drawsDiagram, !hasLayout {
            _ = try await webView.evaluateJavaScript(
                Self.layoutScript + "\n;null", in: nil, contentWorld: .defaultClient)
            hasLayout = true
        }
        if drawing.block.drawsMap { request["map"] = Self.resource("world", "json") }
        let answer: Answer? = try await call("return await ohmVisual.render(request)", ["request": request])
        guard let answer else { throw CancellationError() }
        if let failure = answer.failure { throw failure == "diagram" ? OrbitAskVisualFailure.diagram : .empty }
        guard let height = answer.height, height > 0 else { throw OrbitAskVisualFailure.empty }
        return (CGSize(width: answer.width ?? 0, height: height), answer.drawing == true)
    }

    func apply(_ theme: OrbitAskVisualTheme) {
        guard isLoaded else { return }
        Task { _ = try? await run("ohmVisual.theme(theme)", ["theme": Self.theme(theme)]) }
    }

    /// Takes the visual out, so the page can wait for another.
    func clear() {
        onSize = nil
        onRequest = nil
        onStop = nil
        webView.removeFromSuperview()
        guard isLoaded else { return }
        Task { _ = try? await run("ohmVisual.clear()", [:]) }
    }

    // MARK: - Actions - Keeping and exporting

    func state() async -> OrbitAskVisualState? {
        try? await call("return ohmVisual.state()", [:])
    }

    /// The visual's one SVG as a file of its own.
    func svg() async -> Data? {
        (try? await run("return ohmVisual.drawing()", [:]) as? String)?.data(using: .utf8)
    }

    func picture() async -> CGImage? {
        guard webView.bounds.width > 0, webView.bounds.height > 0 else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        return try? await webView.takeSnapshot(configuration: configuration).ohmCGImage
    }

    // MARK: - Actions - Page

    private func load() {
        isLoaded = false
        hasLayout = false
        shellLoad = webView.loadHTMLString(Self.shell, baseURL: nil)
    }

    private func loaded() async throws {
        guard !isLoaded else { return }
        try await withCheckedThrowingContinuation { waiting.append($0) }
    }

    private func settle(_ result: Result<Void, any Error>) {
        let settled = waiting
        waiting.removeAll()
        for continuation in settled { continuation.resume(with: result) }
    }

    @discardableResult
    private func run(_ body: String, _ arguments: [String: Any]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, contentWorld: .defaultClient)
    }

    private func call<Value: Decodable>(_ body: String, _ arguments: [String: Any]) async throws -> Value? {
        guard let answer = try await run(body, arguments), JSONSerialization.isValidJSONObject(answer) else {
            return nil
        }
        return try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: answer))
    }

    fileprivate func receive(_ body: Any) {
        guard JSONSerialization.isValidJSONObject(body),
            let data = try? JSONSerialization.data(withJSONObject: body),
            let post = try? JSONDecoder().decode(Post.self, from: data)
        else { return }
        if let height = post.height, let width = post.width, height > 0 {
            onSize?(CGSize(width: width, height: height))
        }
        if let address = post.open, let url = URL(string: address), ExternalWebLink.accepts(url) {
            onRequest?(.open(url))
        }
        if let prompt = post.ask, !prompt.isEmpty { onRequest?(.ask(prompt)) }
        if let seconds = post.seek, seconds >= 0 { onRequest?(.seek(seconds)) }
    }

    /// No request leaves the page, and `script` is all that may run in it.
    static func policy(script: String) -> String {
        """
        default-src 'none'; script-src \(script); style-src 'unsafe-inline'; img-src data:; font-src data:; \
        form-action 'none'; base-uri 'none'
        """
    }

    static func html(policy: String, title: String = "", rest: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="x-dns-prefetch-control" content="off"><meta name="referrer" content="no-referrer">\
        <meta http-equiv="Content-Security-Policy" content="\(policy)">\
        <meta name="viewport" content="width=device-width, initial-scale=1"><title>\(title)</title>\
        <style>\(resource("visual", "css"))</style><style id="ohm-theme"></style>\
        </head><body><div id="ohm-root"></div>\(rest)</body></html>
        """
    }

    static func theme(_ theme: OrbitAskVisualTheme) -> [String: Any] {
        ["scheme": theme.scheme, "values": theme.values]
    }

    static func resource(_ name: String, _ type: String) -> String {
        // The app keeps them in its own bundle, the Chromium build in its framework's.
        guard let url = Bundle(for: OrbitAskVisualDocument.self).url(forResource: name, withExtension: type),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { preconditionFailure("Ohm ships \(name).\(type) for Ask visuals.") }
        return text
    }
}

// MARK: - WKNavigationDelegate

extension OrbitAskVisualDocument: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        // Ohm's own document, once. A link, a refresh, a form or a reload is never followed.
        let isShell =
            shellLoad != nil && !isLoaded && action.targetFrame?.isMainFrame == true
            && action.navigationType == .other && action.request.url?.absoluteString == "about:blank"
        decisionHandler(isShell ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        guard navigation === shellLoad else { return }
        isLoaded = true
        settle(.success(()))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        settle(.failure(OrbitAskVisualFailure.stopped))
        let stopped = onStop
        load()
        stopped?()
    }
}

/// Hands the page's posts to its document without keeping the document alive.
private final class OrbitAskVisualPosts: NSObject, WKScriptMessageHandler {
    private weak var document: OrbitAskVisualDocument?

    init(document: OrbitAskVisualDocument) {
        self.document = document
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame else { return }
        document?.receive(message.body)
    }
}
