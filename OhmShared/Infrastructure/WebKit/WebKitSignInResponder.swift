import Foundation
import WebKit

/// A server's request for a user name and password during a WebKit load or
/// download. A challenge the core's rules prompt for goes to the core as a
/// question about `page`, which the page's Space's saved sign-in or the person
/// answers; one the rules leave to the system, cancel or step aside from never
/// reaches it.
@MainActor
struct WebKitSignInResponder: AuthenticationResponder {
    // MARK: - Variables

    let challenge: URLAuthenticationChallenge
    let page: WebKitEnginePage?

    /// The sign-in session of the page whose load was challenged, which
    /// forgets its attempt when the challenge is cancelled. A download has
    /// none.
    let session: BrowserHTTPAuthenticationSession?

    let completionHandler: @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void

    /// The site that sent the challenge, such as `https://intranet.example`,
    /// which a single sign-on extension's hosts may cover.
    private var site: URL? {
        let space = challenge.protectionSpace
        var components = URLComponents()
        components.scheme = space.protocol
        components.host = space.host
        let defaultPort = space.protocol == NSURLProtectionSpaceHTTPS ? 443 : 80
        components.port = space.port > 0 && space.port != defaultPort ? space.port : nil
        return components.url
    }

    // MARK: - Actions - Answering

    /// Answers the challenge the way the core's rules handle it. For a method
    /// only a credential the system has answers, such as Negotiate, the rules
    /// first learn whether the system holds a Kerberos ticket or a single
    /// sign-on extension for the site can get one.
    func answer() {
        let method = AuthenticationMethod(authenticationMethod: challenge.protectionSpace.authenticationMethod)
        guard method.usesSystemCredential else {
            BrowserAuthenticationChallenge(challenge).handling.respond(on: self)
            return
        }
        let site = self.site
        Task { @MainActor in
            let isAvailable = await SystemKerberosCredential.isAvailable(for: site)
            BrowserAuthenticationChallenge(challenge, hasSystemCredential: isAvailable).handling.respond(on: self)
        }
    }

    func performDefaultHandling() {
        completionHandler(.performDefaultHandling, nil)
    }

    func cancelChallenge() {
        session?.authenticationFailed()
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    /// The system then raises the server's next scheme, such as NTLM after
    /// Negotiate, as a challenge of its own; with none, the load ends with the
    /// server's response.
    func tryNextScheme() {
        completionHandler(.rejectProtectionSpace, nil)
    }

    func promptForCredentials() {
        guard let page, let question = AuthenticationQuestion(challenge) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        page.ask(question) { credential in
            guard let credential else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            completionHandler(
                .useCredential,
                URLCredential(user: credential.username, password: credential.password, persistence: .none))
        }
    }
}
