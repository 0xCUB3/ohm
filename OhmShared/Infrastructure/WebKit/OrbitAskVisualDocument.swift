import CoreGraphics
import Foundation
import OhmCore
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
    var turnID: UUID?
    var key: String { (turnID?.uuidString ?? "") + block.key }
    /// Whether times such as 25:01 name moments of a video.
    var hasMoments = false
    /// Whether it fills a sheet and scrolls, rather than sitting in the chat.
    var isFullSize = false
}

enum OrbitAskVisualFailure: Error, Equatable {
    /// The visual drew nothing.
    case empty
    case program(String)
    /// Ohm can't draw this kind of diagram.
    case diagram
    /// The page that draws it stopped.
    case stopped
}

/// The one page an Ask visual is ever drawn in.
///
/// What a model wrote is untrusted, so the page is built around keeping it in:
/// - It loads one document, Ohm's own, and refuses every other navigation.
/// - Page scripts are off. Ohm's isolated content world can start a dedicated
///   worker with no DOM or bridge. Only cleaned markup comes back into the page.
/// - The blank document has an opaque origin. CSP and content rules deny network.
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
        let reason: String?
    }

    /// One post from the page: its size, or one request.
    private struct Post: Decodable {
        let generation: Int
        let height: CGFloat?
        let width: CGFloat?
        let open: String?
        let ask: String?
        let seek: Int?
        let state: OrbitAskVisualState?
    }

    // MARK: - Static Variables

    private static let offline = Task {
        // WebKit content blockers do not accept regex alternation.
        let rules = ["https?", "wss?", "ftp", "file"].map { scheme in
            #"{"trigger":{"url-filter":"^\#(scheme):"},"action":{"type":"block"}}"#
        }
        return try await BrowserContentRuleListCompiler.compile(
            identifier: "OhmAskVisualOffline", source: "[" + rules.joined(separator: ",") + "]")
    }

    static let handlerName = "ohmVisual"

    // MARK: - Variables

    let webView: OrbitAskVisualWebView
    private let pack = AskPack.current
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// Hears the visual's height each time it changes, with the width it has it at.
    var onState: ((OrbitAskVisualState) -> Void)?
    var onSize: (@MainActor (CGSize) -> Void)?
    var onRequest: (@MainActor (OrbitAskVisualRequest) -> Void)?
    /// The page's process went away, so what it showed is gone.
    var onStop: (@MainActor () -> Void)?

    private var shellLoad: WKNavigation?
    private var expectsShell = false
    private var isLoaded = false
    private var generation = 0
    private var isOffline = false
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
                source: pack[.script], injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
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
        if !isOffline {
            let rules = try await Self.offline.value
            webView.configuration.userContentController.add(rules)
            isOffline = true
        }
        try await loaded()
        try Task.checkCancellation()
        generation += 1
        let current = generation
        webView.scrollsItself = drawing.isFullSize
        var request: [String: Any] = [
            "generation": current, "source": drawing.block.source,
            "kind": drawing.block.kind == .html ? "html" : drawing.block.kind.name,
            "theme": Self.theme(drawing.theme), "moments": drawing.hasMoments, "full": drawing.isFullSize,
        ]
        if let state = drawing.state, let data = try? encoder.encode(state),
            let object = try? JSONSerialization.jsonObject(with: data)
        {
            request["state"] = object
        }
        // Only a visual with a diagram or a map pays for what draws it.
        if drawing.block.drawsDiagram, !hasLayout {
            _ = try await webView.evaluateJavaScript(
                pack[.layout] + "\n;null", in: nil, contentWorld: .defaultClient)
            hasLayout = true
        }
        if drawing.block.drawsMap { request["map"] = pack[.world] }
        guard current == generation else { throw CancellationError() }
        let answer: Answer? = try await call("return await ohmVisual.render(request)", ["request": request])
        guard current == generation, let answer else { throw CancellationError() }
        if answer.failure == "program" { throw OrbitAskVisualFailure.program(answer.reason ?? "Script failed") }
        if let failure = answer.failure { throw failure == "diagram" ? OrbitAskVisualFailure.diagram : .empty }
        guard let height = answer.height, height > 0 else { throw OrbitAskVisualFailure.empty }
        return (CGSize(width: answer.width ?? 0, height: height), answer.drawing == true)
    }

    func apply(_ theme: OrbitAskVisualTheme) {
        guard isLoaded else { return }
        Task { [generation] in
            guard generation == self.generation else { return }
            _ = try? await run("ohmVisual.theme(theme)", ["theme": Self.theme(theme)])
        }
    }

    /// Takes the visual out, so the page can wait for another.
    func clear(detaching: Bool = true) {
        generation += 1
        onState = nil
        onSize = nil
        onRequest = nil
        onStop = nil
        if detaching { webView.removeFromSuperview() }
        guard isLoaded else { return }
        webView.evaluateJavaScript("ohmVisual.clear()", in: nil, in: .defaultClient) { _ in }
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
        let shell = Self.html(policy: Self.policy(script: "'none'"), pack: pack, rest: "")
        expectsShell = true
        shellLoad = webView.loadHTMLString(shell, baseURL: nil)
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
        return try decoder.decode(Value.self, from: JSONSerialization.data(withJSONObject: answer))
    }

    fileprivate func receive(_ body: Any) {
        guard JSONSerialization.isValidJSONObject(body),
            let data = try? JSONSerialization.data(withJSONObject: body),
            let post = try? decoder.decode(Post.self, from: data), post.generation == generation
        else { return }
        if let state = post.state, data.count <= 256 * 1024 { onState?(state) }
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
        connect-src 'none'; worker-src blob:; form-action 'none'; base-uri 'none'
        """
    }

    static func html(policy: String, title: String = "", pack: AskPack, rest: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="x-dns-prefetch-control" content="off"><meta name="referrer" content="no-referrer">\
        <meta http-equiv="Content-Security-Policy" content="\(policy)">\
        <meta name="viewport" content="width=device-width, initial-scale=1"><title>\(title)</title>\
        <style>\(pack[.style])</style><style id="ohm-theme"></style>\
        </head><body><div id="ohm-root"></div>\(rest)</body></html>
        """
    }

    static func theme(_ theme: OrbitAskVisualTheme) -> [String: Any] {
        ["scheme": theme.scheme, "values": theme.values]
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
            expectsShell && shellLoad != nil && !isLoaded && action.targetFrame?.isMainFrame == true
            && action.navigationType == .other && action.request.url?.absoluteString == "about:blank"
        expectsShell = false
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
