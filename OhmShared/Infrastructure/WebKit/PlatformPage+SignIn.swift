import Foundation
import WebKit

/// A server's request for a user name and password, answered through the core.
extension BrowserPlatformPage {
    /// Opens the site whose certificate couldn't be verified, for the person who chose to. Nil when the page failed for
    /// anything else. Another certificate asks again.
    var visitUnverifiedSite: (() -> Void)? {
        guard let failure = live.failure, failure.error == .secureConnectionFailed,
            let identity = pendingServerTrustIdentity,
            failure.url.flatMap(URL.init(string:))?.host()?.lowercased() == identity.host.lowercased()
        else { return nil }
        return { [self] in
            serverTrustOverrides.approve(identity, for: profileID)
            retryAfterNavigationFailure()
        }
    }

    /// Answers `challenge` for a load of this page: a certificate the person
    /// trusted for this profile is accepted, any other certificate takes
    /// WebKit's own handling and is kept for the page to explain, and a
    /// sign-in goes through the core.
    @objc(webView:didReceiveAuthenticationChallenge:completionHandler:)
    func webView(
        _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if let identity = BrowserServerTrustIdentity.challengeIdentity(for: challenge) {
            if serverTrustOverrides.isApproved(identity, for: profileID),
                let trust = challenge.protectionSpace.serverTrust
            {
                pendingServerTrustIdentity = nil
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                pendingServerTrustIdentity = identity
                completionHandler(.performDefaultHandling, nil)
            }
            return
        }
        WebKitSignInResponder(
            challenge: challenge, page: webKitEnginePage, session: httpAuthenticationSession,
            completionHandler: completionHandler
        ).answer()
    }
}
