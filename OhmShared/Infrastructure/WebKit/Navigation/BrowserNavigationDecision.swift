import Foundation
import WebKit

/// What a WebKit page does with one navigation before the core judges its link.
/// Each decision answers WebKit itself: a plain policy, a hand-off that cancels
/// and passes the URL to the platform's opener, or the page's own link handling.
struct BrowserNavigationDecision: Equatable, Sendable {
    // MARK: - Static Variables

    /// WebKit may load it; the page's link handling decides the rest.
    static let allow = BrowserNavigationDecision(name: "allow", destination: nil) {
        page, navigationAction, webView, decisionHandler in
        page.decideLinkPolicy(for: navigationAction, in: webView, decisionHandler: decisionHandler)
    }
    /// WebKit downloads it.
    static let download = BrowserNavigationDecision(name: "download", destination: nil) { _, _, _, decisionHandler in
        decisionHandler(.download)
    }
    /// Nothing may load this URL and nothing may open it.
    static let blockScheme = BrowserNavigationDecision(name: "blockScheme", destination: nil) {
        _, _, _, decisionHandler in
        decisionHandler(.cancel)
    }
    private static let multiPartTLDSuffixes: Set<String> = ["co", "com", "org", "net", "gov", "edu", "ac"]
    private static let multiPartPublicSuffixes: Set<String> = [
        "ne.jp", "co.jp", "or.jp", "go.jp", "ac.jp", "ed.jp", "gr.jp", "lg.jp",
    ]
    private static let sharedHostingSuffixes: Set<String> = [
        "github.io",
        "pages.dev",
        "vercel.app",
        "netlify.app",
        "herokuapp.com",
        "appspot.com",
        "cloudfront.net",
        "amazonaws.com",
        "s3.amazonaws.com",
        "firebaseapp.com",
        "web.app",
        "azurewebsites.net",
        "azurestaticapps.net",
        "fly.dev",
        "onrender.com",
        "workers.dev",
        "blogspot.com",
        "wordpress.com",
        "tumblr.com",
        "wixsite.com",
        "webflow.io",
        "squarespace.com",
        "notion.site",
        "myshopify.com",
        "glitch.me",
        "replit.app",
        "repl.co",
        "supabase.co",
        "r2.dev",
    ]

    // MARK: - Types

    /// Answers WebKit for one navigation on the page that received it.
    typealias Apply =
        @MainActor @Sendable (
            BrowserPlatformPage, WKNavigationAction, WKWebView,
            _ decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) -> Void

    // MARK: - Variables

    let name: String
    /// The destination a new tab or a hand-off names.
    let destination: URL?
    private let apply: Apply

    // MARK: - Initializers

    private init(name: String, destination: URL?, apply: @escaping Apply) {
        self.name = name
        self.destination = destination
        self.apply = apply
    }

    // MARK: - Actions - Decisions

    /// A navigation with no target frame wants a new tab.
    static func openInNewTab(_ url: URL) -> BrowserNavigationDecision {
        BrowserNavigationDecision(name: "openInNewTab", destination: url) {
            page, navigationAction, webView, decisionHandler in
            // Allow WebKit to continue to WKUIDelegate.createWebViewWith,
            // where Ohm can apply the owning Space's pop-up policy exactly once.
            page.decideLinkPolicy(for: navigationAction, in: webView, decisionHandler: decisionHandler)
        }
    }

    /// Another application owns this URL. The page cancels and hands it over.
    static func handOffToSystem(_ url: URL) -> BrowserNavigationDecision {
        BrowserNavigationDecision(name: "handOffToSystem", destination: url) {
            page, navigationAction, _, decisionHandler in
            // Cancelling before `prepareForNavigation` is what keeps the
            // hand-off out of the error page: nothing is pending to fail, and
            // WebKit's own cancellation error is an expected interruption.
            page.externalSchemeCoordinator.handOff(
                destinationURL: url,
                trigger: BrowserPopupTrigger.classify(navigationAction.navigationType),
                origin: navigationAction.requestingOrigin(fallingBackTo: page.live.displayURL)
            )
            decisionHandler(.cancel)
        }
    }

    static func classify(
        url: URL?,
        hasTargetFrame: Bool,
        shouldPerformDownload: Bool,
        isAppInitiated: Bool = false,
        navigationType: WKNavigationType = .other,
        isAppInitiatedRedirect: Bool = false
    ) -> BrowserNavigationDecision {
        // The scheme is settled first: a `mailto:` link with `target="_blank"`
        // belongs to the mail client, not to a new Ohm tab, and a scheme Ohm
        // refuses must not become a download either.
        // Only strict `isAppInitiated` may authorize non-web schemes such as `file:`.
        switch SchemeHandling.disposition(
            for: url,
            isAppInitiated: isAppInitiated
        ).kind {
        case .engine:
            break
        case .blocked:
            return .blockScheme
        case .handOff:
            if let url {
                return .handOffToSystem(url)
            }
        }
        // Only explicit link clicks (including local `file:` documents with
        // `<a download>`) and web-initiated programmatic downloads honor
        // `shouldPerformDownload`. App-initiated loads, redirects from them,
        // reloads, and history traversals must never download a page.
        let allowsActionDownload =
            navigationType == .linkActivated
            || (!isAppInitiated && !isAppInitiatedRedirect
                && navigationType != .backForward && navigationType != .reload)
        if shouldPerformDownload && allowsActionDownload {
            return .download
        }
        if !hasTargetFrame, let url {
            return .openInNewTab(url)
        }
        return .allow
    }

    /// True when two web URLs share the same registrable domain (for example
    /// `youtube.com` and `www.youtube.com`).
    static func sameRegistrableSite(_ lhs: URL, as rhs: URL) -> Bool {
        guard lhs.webScheme != nil, rhs.webScheme != nil,
            let lhsDomain = registrableDomain(of: lhs),
            let rhsDomain = registrableDomain(of: rhs)
        else { return false }
        return lhsDomain == rhsDomain
    }

    private static func registrableDomain(of url: URL) -> String? {
        guard
            let host = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".[]")),
            !host.isEmpty
        else { return nil }
        if host == "localhost" || host.hasSuffix(".localhost") || host.contains(":") {
            return host
        }
        let labels = host.split(separator: ".")
        guard labels.count >= 2 else { return host }
        // Require exact host equality for IPv4 literals (and all-numeric dotted hosts).
        if labels.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) {
            return host
        }
        let baseDomain = labels.suffix(2).joined(separator: ".")
        if sharedHostingSuffixes.contains(baseDomain)
            || (labels.count >= 3
                && sharedHostingSuffixes.contains(labels.suffix(3).joined(separator: ".")))
        {
            return host
        }
        if labels.count >= 3 {
            let secondLevel = String(labels[labels.count - 2])
            if secondLevel == "blogspot" {
                return host
            }
            if multiPartPublicSuffixes.contains(baseDomain)
                || (labels.last?.count == 2 && multiPartTLDSuffixes.contains(secondLevel))
            {
                if labels.count >= 4, labels[labels.count - 3] == "blogspot" {
                    return host
                }
                return labels.suffix(3).joined(separator: ".")
            }
        }
        return baseDomain
    }

    /// Answers WebKit for `navigationAction` on `page`.
    @MainActor func apply(
        to page: BrowserPlatformPage,
        for navigationAction: WKNavigationAction,
        in webView: WKWebView,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        apply(page, navigationAction, webView, decisionHandler)
    }

    // MARK: - Equatable

    static func == (lhs: BrowserNavigationDecision, rhs: BrowserNavigationDecision) -> Bool {
        lhs.name == rhs.name && lhs.destination == rhs.destination
    }
}
