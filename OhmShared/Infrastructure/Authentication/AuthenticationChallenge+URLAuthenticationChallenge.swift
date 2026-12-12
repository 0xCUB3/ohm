import Foundation

extension BrowserAuthenticationChallenge {
    init(_ challenge: URLAuthenticationChallenge, hasSystemCredential: Bool = false) {
        let protectionSpace = challenge.protectionSpace
        self.init(
            authenticationMethod: AuthenticationMethod(
                authenticationMethod: protectionSpace.authenticationMethod
            ),
            isProxy: protectionSpace.isProxy(),
            previousFailureCount: challenge.previousFailureCount,
            protectionSpace: BrowserHTTPAuthenticationProtectionSpace(protectionSpace),
            descriptor: BrowserHTTPAuthenticationDescriptor(challenge: challenge),
            proposedUsername: challenge.proposedCredential?.user,
            hasSystemCredential: hasSystemCredential
        )
    }
}
