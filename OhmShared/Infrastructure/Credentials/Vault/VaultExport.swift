import Foundation
import LocalAuthentication
import Observation
import OhmCore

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

/// Hands one Space's passwords, verification codes and passkeys to an app the person chooses in the
/// system's sheet. Each export asks the device owner first, and a locked or private Space never exports.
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
    /// Whether a Space is locked. Unknown Spaces count as locked.
    @ObservationIgnored private let isLocked: @MainActor (UUID) -> Bool
    @ObservationIgnored private let now: @MainActor () -> Date

    // MARK: - Initializers

    init(
        passkeyStore: any VaultPasskeyStoring, auditLog: VaultAuditLog,
        authenticator: any BrowserDeviceAuthenticating, isLocked: @escaping @MainActor (UUID) -> Bool,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.passkeyStore = passkeyStore
        self.auditLog = auditLog
        self.authenticator = authenticator
        self.isLocked = isLocked
        self.now = now
    }

    // MARK: - Actions - Exporting

    /// Exports everything the Space keeps, or only `ids`, once the device owner approves. Their
    /// passwords are read only after they also chose where to send them.
    func export(
        from spaceID: UUID, only ids: Set<UUID>? = nil, browser: BrowserStore,
        through exporter: any VaultCredentialExporting
    ) async {
        if case .working = state { return }
        state = .working
        do {
            var approved = try await approve(spaceID, browser: browser)
            try await exporter.requestDestination()
            if now().timeIntervalSince(approved) > Self.approvalLifetime {
                approved = try await approve(spaceID, browser: browser)
            }
            let batch = try await batch(from: spaceID, only: ids, browser: browser)
            guard !batch.isEmpty else { throw CredentialVaultError.missingCredential }
            // Reading took a moment, in which the Space may have been locked.
            _ = try requireAccess(to: spaceID, browser: browser)
            try await exporter.send(batch)
            await record(.allowed, spaceID: spaceID, detail: batch.report.summary)
            state = .done(batch.report)
        } catch {
            let isCancelled = Self.isCancellation(error)
            await record(
                isCancelled ? .denied : .failed, spaceID: spaceID, detail: isCancelled ? "Cancelled" : "Not exported")
            state = isCancelled ? .idle : .failed(Self.message(for: error))
        }
    }

    /// Forgets the last result.
    func dismiss() {
        if case .working = state { return }
        state = .idle
    }

    /// The Space, unless it is private, gone or locked.
    private func requireAccess(to spaceID: UUID, browser: BrowserStore) throws -> SpaceModel {
        guard !browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        guard let space = browser.spaceModel(spaceID) else { throw CredentialVaultError.missingSpace }
        guard !isLocked(spaceID) else { throw OhmVaultError.lockedSpaceBlocked }
        return space
    }

    /// Asks the device owner, and answers when they approved.
    private func approve(_ spaceID: UUID, browser: BrowserStore) async throws -> Date {
        let name = try requireAccess(to: spaceID, browser: browser).settings.name
        guard try await authenticator.authenticate(reason: String(localized: "export passwords from \(name)")) else {
            throw OhmVaultError.userDeclined
        }
        _ = try requireAccess(to: spaceID, browser: browser)
        return now()
    }

    private func batch(from spaceID: UUID, only ids: Set<UUID>?, browser: BrowserStore) async throws -> CXFExportBatch {
        let space = try requireAccess(to: spaceID, browser: browser)
        let logins = try await browser.credentialRecords(in: spaceID)
            .filter { record in
                // An account from elsewhere keeps no password, and no other app could sign in with it.
                record.credential.descriptor.scope.provider == nil
                    && ids?.contains(record.credential.descriptor.id) ?? true
            }
        var passkeys: [VaultPasskeyRecord] = []
        for metadata in try await passkeyStore.usablePasskeys(in: spaceID) where ids?.contains(metadata.id) ?? true {
            guard let record = try await passkeyStore.passkeyRecord(id: metadata.id, in: spaceID) else { continue }
            passkeys.append(record)
        }
        let name = space.settings.name
        return await Task.detached(priority: .userInitiated) { [passkeys] in
            CXFExportBatch(
                accountID: spaceID, accountName: name, logins: logins.map(CXFExportedLogin.init), passkeys: passkeys)
        }.value
    }

    private func record(_ outcome: VaultAuditEntry.Outcome, spaceID: UUID, detail: String) async {
        await auditLog.record(
            VaultAuditEntry(
                spaceID: spaceID, origin: "credential-exchange", actor: "user", action: .exportCXF, outcome: outcome,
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
        case OhmVaultError.lockedSpaceBlocked:
            String(localized: "This Space is locked. Unlock it, then try again.")
        case OhmVaultError.privateSpaceBlocked:
            String(localized: "A private window has no passwords to export.")
        case CredentialVaultError.missingCredential:
            String(localized: "There’s nothing to export.")
        case CocoaError.xpcConnectionInvalid:
            // How the system turns away an app without the AutoFill Credential Provider entitlement.
            String(localized: "The system doesn’t let this copy of Ohm export passwords.")
        default:
            error.localizedDescription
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
