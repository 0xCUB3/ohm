import AuthenticationServices
import LocalAuthentication
import SwiftUI

/// Fills what Ohm keeps wherever the system's AutoFill asks, in Ohm and in every
/// other app, once the person proved who they are. It shows nothing of its own
/// but a list, where they opened one to choose from. It also is what lets Apple
/// Passwords export to Ohm.
final class OhmCredentialProviderViewController: ASCredentialProviderViewController {
    // MARK: - Types

    /// What the system asks for.
    private enum Wanted {
        case saved(AutofillVault.Choice.Kind, id: UUID, clientDataHash: Data?)
        case newPasskey(ASPasskeyCredentialRequest)

        init?(_ request: any ASCredentialRequest) {
            guard let id = request.credentialIdentity.recordIdentifier.flatMap(UUID.init(uuidString:)) else { return nil }
            switch request.type {
            case .password: self = .saved(.password, id: id, clientDataHash: nil)
            case .oneTimeCode: self = .saved(.code, id: id, clientDataHash: nil)
            case .passkeyAssertion:
                guard let passkey = request as? ASPasskeyCredentialRequest else { return nil }
                self = .saved(.passkey, id: id, clientDataHash: passkey.clientDataHash)
            default: return nil
            }
        }
    }

    // MARK: - Variables

    private let vault = AutofillVault()

    // MARK: - Actions - Filling

    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        guard let wanted = Wanted(credentialRequest) else { return cancel(.credentialIdentityNotFound) }
        Task { await provide(wanted, isShown: false) }
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        guard let wanted = Wanted(credentialRequest) else { return cancel(.credentialIdentityNotFound) }
        Task { await provide(wanted, isShown: true) }
    }

    override func prepareInterface(forPasskeyRegistration registrationRequest: any ASCredentialRequest) {
        guard let request = registrationRequest as? ASPasskeyCredentialRequest else { return cancel(.failed) }
        Task { await provide(.newPasskey(request), isShown: true) }
    }

    private func provide(_ wanted: Wanted, isShown: Bool, isVerified: Bool = false) async {
        do {
            if case .newPasskey(let request) = wanted {
                guard request.supportedAlgorithms.contains(.ES256),
                    let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity
                else { return cancel(.failed) }
                let excluded = request.excludedCredentials?.map(\.credentialID) ?? []
                guard await !vault.holds(anyOf: excluded, for: identity.relyingPartyIdentifier) else {
                    return cancel(.matchedExcludedCredential)
                }
            }
            if !isVerified { try await verifyOwner() }
            switch wanted {
            case .saved(.password, let id, _):
                await extensionContext.completeRequest(withSelectedCredential: try await vault.password(of: id))
            case .saved(.code, let id, _):
                await extensionContext.completeOneTimeCodeRequest(using: try await vault.code(of: id))
            case .saved(.passkey, let id, let hash):
                await extensionContext.completeAssertionRequest(
                    using: try await vault.assertion(of: id, clientDataHash: hash ?? Data()))
            case .newPasskey(let request):
                guard let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity else { return }
                await extensionContext.completeRegistrationRequest(
                    using: try await vault.register(identity, clientDataHash: request.clientDataHash))
            }
        } catch let error as LAError {
            // Asked again where the system can show it, if it couldn't here.
            cancel(isShown || error.code == .userCancel ? .userCanceled : .userInteractionRequired)
        } catch {
            cancel(.credentialIdentityNotFound)
        }
    }

    private func verifyOwner() async throws {
        try await LAContext().evaluatePolicy(
            .deviceOwnerAuthentication, localizedReason: String(localized: "fill your sign-in"))
    }

    private func cancel(_ code: ASExtensionError.Code) {
        extensionContext.cancelRequest(withError: ASExtensionError(code))
    }

    // MARK: - Actions - Choosing

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        choose(for: serviceIdentifiers) { [vault] in try await vault.loginChoices(.password) }
    }

    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        choose(for: serviceIdentifiers) { [vault] in try await vault.loginChoices(.code) }
    }

    override func prepareCredentialList(
        for serviceIdentifiers: [ASCredentialServiceIdentifier],
        requestParameters: ASPasskeyCredentialRequestParameters
    ) {
        choose(for: serviceIdentifiers, clientDataHash: requestParameters.clientDataHash) { [vault] in
            try await vault.passkeyChoices(for: requestParameters) + vault.loginChoices(.password)
        }
    }

    private func choose(
        for services: [ASCredentialServiceIdentifier], clientDataHash: Data? = nil,
        from choices: @escaping @Sendable () async throws -> [AutofillVault.Choice]
    ) {
        let hosts = services.map { $0.type == .URL ? URL(string: $0.identifier)?.host() ?? "" : $0.identifier }
        show(
            AutofillPicker(
                hosts: hosts,
                load: { [weak self] in
                    // The list says where the person has accounts.
                    do { try await self?.verifyOwner() } catch {
                        await self?.cancel(.userCanceled)
                        throw error
                    }
                    return try await choices()
                },
                take: { [weak self] choice in
                    Task {
                        await self?.provide(
                            .saved(choice.kind, id: choice.id, clientDataHash: clientDataHash), isShown: true,
                            isVerified: true)
                    }
                }, cancel: { [weak self] in self?.cancel(.userCanceled) }))
    }

    private func show(_ picker: AutofillPicker) {
        #if os(iOS)
            let host = UIHostingController(rootView: picker)
            addChild(host)
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view)
            host.didMove(toParent: self)
        #else
            let host = NSHostingView(rootView: picker.frame(width: 420, height: 460))
            view = host
            preferredContentSize = host.fittingSize
        #endif
    }

    #if os(macOS)
        override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1)) }
    #endif
}
