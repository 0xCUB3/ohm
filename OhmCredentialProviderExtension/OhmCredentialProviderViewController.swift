import AuthenticationServices

/// Minimal Credential Provider Extension declaring Credential Exchange (FIDO CXF)
/// support. Apple Passwords on macOS 26+ and iOS 26+ lists Ohm as an "Export Data
/// to Another App" destination only when this extension and its app are both signed
/// with the AutoFill Credential Provider entitlement.
final class OhmCredentialProviderViewController: ASCredentialProviderViewController {
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        extensionContext.cancelRequest(
            withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
    }

    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        extensionContext.cancelRequest(
            withError: NSError(domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
    }
}
