import Foundation

extension AuthenticationQuestion {
    /// The question a server's challenge for an HTTP user name and password
    /// asks, or nil for any other challenge.
    init?(_ challenge: URLAuthenticationChallenge) {
        let space = challenge.protectionSpace
        let scheme: AuthenticationScheme
        var realm = space.realm
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodHTTPBasic: scheme = .basic
        case NSURLAuthenticationMethodHTTPDigest: scheme = .digest
        case NSURLAuthenticationMethodNTLM:
            // NTLM has no realm; Foundation puts the server's host there.
            scheme = .ntlm
            realm = nil
        default: return nil
        }
        let address =
            challenge.failureResponse?.url?.absoluteString
            ?? "\(space.protocol ?? "https")://\(space.host):\(space.port)/"
        self.init(
            url: address, host: space.host, port: space.port, realm: realm, scheme: scheme,
            isProxy: space.isProxy(), previousFailures: challenge.previousFailureCount)
    }
}
