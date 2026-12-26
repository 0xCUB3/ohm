import Foundation
import LocalAuthentication
import Observation
import OhmCore
import Security

/// Brings the passwords, verification codes and passkeys another app hands over into the library.
/// Every incoming item ends with one outcome, nothing saved is replaced, and an import that
/// stops keeps what it saved and goes on from there.
@Observable
@MainActor
final class VaultImport {
    // MARK: - Types

    /// Where the import is, and what the person can do next.
    enum State {
        case empty
        /// Waiting for the other app's items, or comparing them with what is saved.
        case reading
        /// Waiting for the person. An import they stopped is ready to go on.
        case ready(Preview)
        case working(Progress)
        case done(CXFImportReport)
        /// Nothing more is saved. What was not saved yet can be tried again when `canRetry`.
        case failed(String, canRetry: Bool)
    }

    /// What importing comes to: items already done and what the rest will do.
    struct Preview {
        let completed: Int
        let report: CXFImportReport
    }

    struct Progress: Equatable {
        let completed: Int
        let total: Int
    }

    /// The items still to import. It holds secrets, so it lives in memory only, outside what views see.
    private struct Run {
        let batch: CXFImportBatch
        /// The Space they are saved in.
        let spaceID: UUID
        let browser: BrowserStore
        /// What became of the items done so far, which are the batch's first `report.recorded`.
        var report: CXFImportReport
        /// Whether the person saw what importing comes to and chose it.
        var isConfirmed = false

        var remaining: CXFImportBatch {
            CXFImportBatch(
                exporterDisplayName: batch.exporterDisplayName, items: Array(batch.items.dropFirst(report.recorded)))
        }
    }

    // MARK: - Static Variables

    /// The least time between two progress updates, so a long import redraws ten times a second.
    private static let progressInterval: Duration = .milliseconds(100)

    /// What one saved login can hold, spelled the way the vault spells it.
    nonisolated static let limits = CXFVaultLimits(
        maximumOrigins: CredentialDescriptor.maximumSites + 1,
        maximumNotesLength: BrowserCredentialExtras.maximumNotesLength,
        canonicalOrigin: { URL(string: $0).flatMap(CredentialOrigin.init(url:))?.description })

    // MARK: - Variables

    private(set) var state = State.empty
    /// Whether items are still to import.
    var isPending: Bool { run != nil }
    /// How many times an import saved something, for a list to load again.
    private(set) var savedRevision = 0
    @ObservationIgnored private var run: Run?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private let passkeyStore: any VaultPasskeyStoring
    @ObservationIgnored private let auditLog: VaultAuditLog
    /// Whether a Space is locked. Unknown Spaces count as locked.
    @ObservationIgnored private let isLocked: @MainActor (UUID) -> Bool

    // MARK: - Initializers

    init(
        passkeyStore: any VaultPasskeyStoring, auditLog: VaultAuditLog,
        isLocked: @escaping @MainActor (UUID) -> Bool
    ) {
        self.passkeyStore = passkeyStore
        self.auditLog = auditLog
        self.isLocked = isLocked
    }

    // MARK: - Actions - Receiving

    /// Takes the items the system holds for `token`. An import that is running finishes first.
    @available(macOS 26.0, iOS 26.0, *)
    func receive(token: UUID, browser: BrowserStore) async {
        await settled()
        run = nil
        state = .reading
        do {
            prepare(try await OhmVaultCXFImporter.importFromSystem(token: token), browser: browser)
            await settled()
        } catch {
            state = .failed(Self.message(for: error, fallback: error.localizedDescription), canRetry: false)
        }
    }

    /// Reads the passwords in a CSV file the person chose, once a running import is done.
    func importCSV(from file: URL, browser: BrowserStore) {
        perform {
            self.run = nil
            self.state = .reading
            let batch = try await Task.detached(priority: .userInitiated) { try Self.batch(from: file) }.value
            try await self.compare(batch, browser: browser)
        }
    }

    /// Compares `batch` with what is saved, once a running import is done, and waits for the
    /// person. Saves nothing.
    func prepare(_ batch: CXFImportBatch, browser: BrowserStore) {
        perform { try await self.compare(batch, browser: browser) }
    }

    private func compare(_ batch: CXFImportBatch, browser: BrowserStore) async throws {
        guard let spaceID = browser.credentialHome else { throw CredentialVaultError.missingSpace }
        run = Run(
            batch: batch, spaceID: spaceID, browser: browser,
            report: CXFImportReport(exporterDisplayName: batch.exporterDisplayName, total: batch.items.count))
        try await preview()
    }

    /// Reads no more of `file` than one byte past the most an import takes, whatever size it claims to be.
    private nonisolated static func batch(from file: URL) throws -> CXFImportBatch {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        guard let handle = try? FileHandle(forReadingFrom: file),
            let data = try? handle.read(upToCount: VaultCSVImporter.maximumBytes + 1) ?? Data()
        else { throw VaultCSVImporter.Failure.unreadable }
        return try VaultCSVImporter.decode(data, named: file.lastPathComponent)
    }

    // MARK: - Actions - Importing

    /// Imports the items that aren't done yet, first or again after a stop or a failure. One that failed
    /// before the person saw what it comes to shows that first.
    func start() {
        switch state {
        case .ready: run?.isConfirmed = true
        case .failed(_, canRetry: true): break
        case .empty, .reading, .working, .done, .failed: return
        }
        guard let run else { return }
        guard run.isConfirmed else {
            state = .reading
            return perform { try await self.preview() }
        }
        state = .working(progress(of: run))
        perform { try await self.importRemaining() }
    }

    /// Stops a running import after the item it is on. What was saved stays, and it can go on later.
    func stop() {
        guard case .working = state else { return }
        work?.cancel()
    }

    /// Forgets the items that aren't imported, or the last result.
    func dismiss() {
        switch state {
        case .reading, .working: return
        case .empty, .ready, .done, .failed:
            run = nil
            state = .empty
        }
    }

    /// Waits for the import to need the person again.
    func settled() async {
        while let current = work {
            await current.value
            if work == current { return }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        let previous = work
        work = Task {
            await previous?.value
            do {
                try await operation()
            } catch {
                state = .failed(Self.message(for: error), canRetry: run != nil)
            }
        }
    }

    private func preview() async throws {
        guard let run else { return }
        state = .reading
        let plan = try await plan(run)
        var report = run.report
        for item in plan.items { report.record(item) }
        guard plan.items.contains(where: { !$0.steps.isEmpty }) else {
            // Nothing is left to save, so there is nothing to ask.
            self.run = nil
            state = .done(report)
            return
        }
        state = .ready(Preview(completed: run.report.recorded, report: report))
    }

    private func importRemaining() async throws {
        guard var run else { return }
        // Planned again here: the person may have saved or changed logins since the preview.
        let plan = try await plan(run)
        let before = run.report.recorded
        let clock = ContinuousClock()
        var published = clock.now

        func finish() async {
            self.run = run
            savedRevision += 1
            guard run.report.recorded > before else { return }
            // Counts only: titles and websites never reach the log.
            await auditLog.record(
                VaultAuditEntry(
                    spaceID: run.spaceID, origin: "credential-exchange", actor: "user", action: .importCXF,
                    outcome: .allowed, detail: run.report.description))
        }

        do {
            for item in plan.items {
                if Task.isCancelled { break }
                try requireAccess(to: run)
                for step in item.steps { try await apply(step, of: run) }
                run.report.record(item)
                if clock.now - published >= Self.progressInterval {
                    published = clock.now
                    state = .working(progress(of: run))
                }
            }
        } catch {
            await finish()
            throw error
        }
        await finish()
        if run.report.recorded == run.batch.items.count {
            self.run = nil
            state = .done(run.report)
        } else {
            // This task is ending, so the preview has nothing to wait for.
            work = nil
            perform { try await self.preview() }
        }
    }

    private func progress(of run: Run) -> Progress {
        Progress(completed: run.report.recorded, total: run.batch.items.count)
    }

    /// Throws unless the Space takes imported passwords right now.
    private func requireAccess(to run: Run) throws {
        guard !run.browser.isPrivateBrowsing else { throw OhmVaultError.privateSpaceBlocked }
        guard run.browser.spaceModel(run.spaceID) != nil else { throw CredentialVaultError.missingSpace }
        guard !isLocked(run.spaceID) else { throw OhmVaultError.lockedSpaceBlocked }
    }

    // MARK: - Actions - Planning

    private func plan(_ run: Run) async throws -> CXFImportPlan {
        try requireAccess(to: run)
        try run.browser.requireImportAccess(in: run.spaceID)
        let records = try await run.browser.credentialVault.records()
        let passkeys = try await passkeyStore.passkeys()
        let batch = run.remaining
        // Comparing thousands of items takes long enough to notice, so it happens off the main actor.
        return await Task.detached(priority: .userInitiated) {
            CXFImportPlan(
                batch: batch,
                existingLogins: records.filter { $0.credential.descriptor.scope == .webForm }.flatMap { record in
                    [record] + record.earlier.map { CredentialVaultRecord(credential: $0, extras: .empty) }
                }.map(CXFStoredLogin.init),
                existingPasskeys: Set(
                    passkeys.map { CXFExistingPasskeyKey(rpId: $0.rpId, credentialID: $0.credentialID) }),
                limits: Self.limits)
        }.value
    }

    // MARK: - Actions - Saving

    /// Makes one planned write. One that fails halfway is made whole by the plan of the next try, which
    /// finds the login it saved and adds what is missing.
    private func apply(_ step: CXFImportPlan.Step, of run: Run) async throws {
        switch step {
        case .addLogin(let id, let login):
            try await add(login, id: id, to: run)
        case .updateLogin(let id, let login):
            try await update(id, adding: login, in: run)
        case .addPasskey(let id, let passkey):
            let metadata = VaultPasskeyMetadata(
                id: id, spaceID: run.spaceID, credentialID: passkey.credentialID, rpId: passkey.rpId,
                userHandle: passkey.userHandle, userName: passkey.userName,
                userDisplayName: passkey.userDisplayName, createdAt: passkey.createdAt ?? Date(),
                hasHMACSecretExtension: passkey.hasHMACSecretExtension,
                hasLargeBlobExtension: passkey.hasLargeBlobExtension,
                // Every app that hands passkeys over keeps them on several devices, and told their sites so.
                isBackupEligible: true)
            try await passkeyStore.savePasskey(
                VaultPasskeyRecord(metadata: metadata, privateKeyData: passkey.privateKeyData))
        }
    }

    private func add(_ login: CXFImportedLogin, id: UUID, to run: Run) async throws {
        let sites = Self.sites(login.origins)
        guard let origin = sites.first else { throw CredentialVaultError.invalidOrigin }
        let created = login.createdAt ?? login.lastModifiedAt ?? Date()
        // The other app's dates, so the newer of two passwords for one account is offered first.
        let changed = max(created, login.lastModifiedAt ?? created)
        let descriptor = CredentialDescriptor(
            id: id, spaceID: run.spaceID, origin: origin, username: login.username,
            displayName: login.title.nilIfEmpty, createdAt: created, updatedAt: changed,
            sites: Array(sites.dropFirst()), passwordChangedAt: login.lastModifiedAt)
        try await run.browser.importCredential(
            BrowserCredential(descriptor: descriptor, password: login.password ?? ""),
            extras: BrowserCredentialExtras(notes: login.notes ?? "", codeLink: login.totp?.otpauthURI()),
            in: run.spaceID)
    }

    /// Adds what `login` brings to the saved login `id`. When that one is gone, can't be read, or now
    /// holds another password, `login` is saved beside it instead of over it.
    private func update(_ id: UUID, adding login: CXFImportedLogin, in run: Run) async throws {
        guard let saved = try await run.browser.credentialVault.credential(id: id),
            let extras = try? await run.browser.credentialVault.extras(id: id) ?? .empty,
            let merged = CXFStoredLogin(CredentialVaultRecord(credential: saved, extras: extras))
                .adding(login, limits: Self.limits)
        else { return try await add(login, id: UUID(), to: run) }
        _ = try await run.browser.editCredential(
            id: id,
            edit: BrowserCredentialEdit(
                title: saved.descriptor.displayName ?? login.title, username: saved.descriptor.username,
                sites: Self.sites(merged.origins), password: merged.password,
                extras: BrowserCredentialExtras(notes: merged.notes, codeLink: merged.codeLink)))
    }

    private static func sites(_ origins: [String]) -> [CredentialOrigin] {
        origins.compactMap { URL(string: $0).flatMap(CredentialOrigin.init(url:)) }
    }

    /// What went wrong, in words for the person. Nothing a login holds appears in it.
    private static func message(for error: any Error, fallback: String? = nil) -> String {
        let defaultMessage =
            fallback ?? String(localized: "Ohm couldn’t save to the Keychain. What was imported so far is kept.")
        switch error {
        case let failure as VaultCSVImporter.Failure:
            return failure.localizedDescription
        case OhmVaultError.lockedSpaceBlocked:
            return String(localized: "This Space is locked. Unlock it, then try again.")
        case OhmVaultError.privateSpaceBlocked, CredentialVaultError.unavailableInPrivateBrowsing:
            return String(localized: "A private window can’t keep passwords.")
        case CredentialVaultError.credentialManagerDisabled:
            return String(localized: "Passwords are turned off in this Space.")
        case CredentialVaultError.missingSpace:
            return String(localized: "The Space this import was for is gone.")
        case SecurityCredentialKeychainError.status(let status):
            return keychainMessage(for: status, fallback: defaultMessage)
        case let error as NSError where error.domain == LAErrorDomain:
            return authenticationMessage(for: LAError.Code(rawValue: error.code), fallback: defaultMessage)
        default:
            return defaultMessage
        }
    }

    private static func keychainMessage(for status: OSStatus, fallback: String) -> String {
        switch status {
        case errSecInteractionNotAllowed:
            #if os(macOS)
                String(
                    localized:
                        "The Keychain is locked. Unlock this Mac, then try again. What was imported so far is kept.")
            #else
                String(
                    localized:
                        "The Keychain is locked. Unlock this device, then try again. What was imported so far is kept.")
            #endif
        case errSecAuthFailed:
            String(localized: "The Keychain rejected authorization. What was imported so far is kept.")
        case errSecMissingEntitlement:
            String(localized: "This copy of Ohm doesn’t have Keychain permission.")
        default:
            fallback
        }
    }

    private static func authenticationMessage(for code: LAError.Code?, fallback: String) -> String {
        switch code {
        case .passcodeNotSet:
            #if os(macOS)
                String(
                    localized: "Set a login password in System Settings > Touch ID & Password to import passwords."
                )
            #else
                String(localized: "Set a passcode in Settings > Face ID & Passcode to import passwords.")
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

extension CXFStoredLogin {
    /// A saved login as an import compares it, with its websites in the vault's spelling.
    init(_ record: CredentialVaultRecord) {
        let descriptor = record.credential.descriptor
        self.init(
            id: descriptor.id, origins: descriptor.origins.map(\.description), username: descriptor.username,
            password: record.credential.password, codeLink: record.extras.codeLink, notes: record.extras.notes)
    }
}
