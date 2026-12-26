import Foundation
import LocalAuthentication
import Observation
import OhmCore
import Security

#if canImport(AuthenticationServices)
    import AuthenticationServices
#endif

// MARK: - Types

/// The system's side of an export: it lets the person choose the receiving app, then carries the
/// credentials there itself, in memory.
@MainActor
protocol VaultCredentialExporting {
    /// Shows the system's sheet and returns once the person chose an app.
    func requestDestination() async throws
    func send(_ batch: CXFExportBatch) async throws
}

/// Hands the saved passwords, verification codes and passkeys to an app the person chooses in the system's
/// sheet. Each export asks the device owner first. What a locked Space covers stays out of it.
/// Only Settings starts one: no agent or automation command reaches it.
@Observable
@MainActor
final class VaultExport {
    // MARK: - Types

    enum State {
        case idle
        case working
        case done(CXFExportReport)
        case failed(String)
    }

    // MARK: - Static Variables

    /// How long the device owner's approval lasts while the system's sheet is open.
    private static let approvalLifetime: TimeInterval = 300

    // MARK: - Variables

    private(set) var state = State.idle
    @ObservationIgnored private let passkeyStore: any VaultPasskeyStoring
    @ObservationIgnored private let auditLog: VaultAuditLog
    @ObservationIgnored private let authenticator: any BrowserDeviceAuthenticating
    @ObservationIgnored private let now: @MainActor () -> Date

    // MARK: - Initializers

    init(
        passkeyStore: any VaultPasskeyStoring, auditLog: VaultAuditLog,
        authenticator: any BrowserDeviceAuthenticating, now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.passkeyStore = passkeyStore
        self.auditLog = auditLog
        self.authenticator = authenticator
        self.now = now
    }

    // MARK: - Actions - Exporting

    /// Exports everything saved, or only `ids`, once the device owner approves. Their
    /// passwords are read only after they also chose where to send them.
    func export(
        only ids: Set<UUID>? = nil, browser: BrowserStore, through exporter: any VaultCredentialExporting
    ) async {
        if case .working = state { return }
        state = .working
        do {
            var approved = try await approve(browser)
            try await exporter.requestDestination()
            if now().timeIntervalSince(approved) > Self.approvalLifetime {
                approved = try await approve(browser)
            }
            let batch = try await batch(only: ids, browser: browser)
            guard !batch.isEmpty else { throw CredentialVaultError.missingCredential }
            try await exporter.send(batch)
            await record(.allowed, detail: batch.report.summary)
            state = .done(batch.report)
        } catch {
            let isCancelled = Self.isCancellation(error)
            await record(
                isCancelled ? .denied : .failed, detail: isCancelled ? "Cancelled" : "Not exported")
            state = isCancelled ? .idle : .failed(Self.message(for: error))
        }
    }

    /// Forgets the last result.
    func dismiss() {
        if case .working = state { return }
        state = .idle
    }

    /// Asks the device owner, and answers when they approved.
    private func approve(_ browser: BrowserStore) async throws -> Date {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        guard try await authenticator.authenticate(reason: String(localized: "export your passwords")) else {
            throw OhmVaultError.userDeclined
        }
        return now()
    }

    private func batch(only ids: Set<UUID>?, browser: BrowserStore) async throws -> CXFExportBatch {
        let logins = try await browser.credentialVault.records()
            .filter { record in
                // An account from elsewhere keeps no password, and no other app could sign in with it.
                record.credential.descriptor.scope.provider == nil
                    && ids?.contains(record.credential.descriptor.id) ?? true
            }
        var passkeys: [VaultPasskeyRecord] = []
        for metadata in try await passkeyStore.passkeys() where ids?.contains(metadata.id) ?? true {
            guard let record = try await passkeyStore.passkeyRecord(id: metadata.id) else { continue }
            passkeys.append(record)
        }
        return await Task.detached(priority: .userInitiated) { [passkeys] in
            CXFExportBatch(
                accountID: UUID(), accountName: "Ohm", logins: logins.map(CXFExportedLogin.init), passkeys: passkeys)
        }.value
    }

    private func record(_ outcome: VaultAuditEntry.Outcome, detail: String) async {
        await auditLog.record(
            VaultAuditEntry(
                spaceID: nil, origin: "credential-exchange", actor: "user", action: .exportCXF, outcome: outcome,
                detail: detail))
    }

    // MARK: - Actions - Errors

    /// Whether the person backed out, in Ohm's prompt or in the system's sheet.
    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError || (error as? OhmVaultError) == .userDeclined { return true }
        let error = error as NSError
        return error.domain == LAErrorDomain
            && [LAError.userCancel, .systemCancel, .appCancel].map(\.rawValue).contains(error.code)
            || error.domain == ASAuthorizationError.errorDomain && error.code == ASAuthorizationError.canceled.rawValue
    }

    private static func message(for error: any Error) -> String {
        switch error {
        case OhmVaultError.privateSpaceBlocked:
            String(localized: "A private window has no passwords to export.")
        case CredentialVaultError.missingCredential:
            String(localized: "There’s nothing to export.")
        case CocoaError.xpcConnectionInvalid:
            // How the system turns away an app without the AutoFill Credential Provider entitlement.
            String(localized: "The system doesn’t let this copy of Ohm export passwords.")
        case SecurityCredentialKeychainError.status(let status):
            keychainMessage(for: status)
        case let error as NSError where error.domain == LAErrorDomain:
            authenticationMessage(for: LAError.Code(rawValue: error.code), fallback: error.localizedDescription)
        default:
            error.localizedDescription
        }
    }

    private static func keychainMessage(for status: OSStatus) -> String {
        switch status {
        case errSecInteractionNotAllowed:
            #if os(macOS)
                String(localized: "The Keychain is locked. Unlock this Mac, then try again.")
            #else
                String(localized: "The Keychain is locked. Unlock this device, then try again.")
            #endif
        case errSecAuthFailed:
            String(localized: "The Keychain rejected authorization. Try again.")
        case errSecMissingEntitlement:
            String(localized: "This copy of Ohm doesn’t have Keychain permission.")
        default:
            String(localized: "Ohm couldn’t read the Keychain. Nothing was exported.")
        }
    }

    private static func authenticationMessage(for code: LAError.Code?, fallback: String) -> String {
        switch code {
        case .passcodeNotSet:
            #if os(macOS)
                String(
                    localized: "Set a login password in System Settings > Touch ID & Password to export passwords."
                )
            #else
                String(localized: "Set a passcode in Settings > Face ID & Passcode to export passwords.")
            #endif
        case .biometryLockout:
            #if os(macOS)
                String(
                    localized:
                        "Touch ID is locked after too many failed attempts. Unlock with your password, then try again.")
            #else
                String(
                    localized:
                        "Biometrics are locked after too many failed attempts. Unlock with your passcode, then try again."
                )
            #endif
        default:
            fallback
        }
    }
}

extension CXFExportReport {
    /// The counts alone, for the activity log.
    fileprivate var summary: String { "passwords=\(passwords) codes=\(codes) passkeys=\(passkeys)" }
}

extension CXFExportedLogin {
    fileprivate init(_ record: CredentialVaultRecord) {
        let descriptor = record.credential.descriptor
        self.init(
            id: descriptor.id, title: descriptor.displayName ?? descriptor.origin.host,
            origins: descriptor.origins.map(\.description), username: descriptor.username,
            password: record.credential.password, codeLink: record.extras.codeLink, notes: record.extras.notes,
            createdAt: descriptor.createdAt, lastModifiedAt: descriptor.passwordChangedAt ?? descriptor.updatedAt)
    }
}

/// The system's exporter, which shows its sheet over the window the manager was made for.
@available(macOS 26.0, iOS 26.0, *)
final class SystemVaultCredentialExporter: VaultCredentialExporting {
    /// Not `Sendable`, though its calls leave the main actor. Only this object uses it, one call at a time.
    nonisolated(unsafe) private let manager: ASCredentialExportManager
    private var version = ASExportedCredentialData.FormatVersion.v1

    init(_ manager: ASCredentialExportManager) {
        self.manager = manager
    }

    func requestDestination() async throws {
        version = try await manager.requestExport().formatVersion
    }

    func send(_ batch: CXFExportBatch) async throws {
        try await manager.exportCredentials(batch.encoded(as: version, exporterDisplayName: "Ohm"))
    }
}
