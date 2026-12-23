import Foundation

// MARK: - Types

/// A Space's saved passwords as settings lists them, and what each login keeps
/// beside its password.
struct CredentialInventory: Sendable {
    let descriptors: [CredentialDescriptor]
    var extras: [UUID: BrowserCredentialExtrasSummary] = [:]
}

/// A login with everything the vault keeps for it, secrets included.
struct CredentialVaultRecord: Sendable {
    let credential: BrowserCredential
    let extras: BrowserCredentialExtras
}

protocol CredentialVault: Sendable {
    func descriptors(in spaceID: UUID) async throws -> [CredentialDescriptor]
    func descriptors(
        matching origin: CredentialOrigin,
        in spaceID: UUID
    ) async throws -> [CredentialDescriptor]
    /// The accounts from elsewhere that sign in to a page at `origin`.
    func providerSignIns(matching origin: CredentialOrigin, in spaceID: UUID) async throws -> [CredentialDescriptor]
    func descriptors(
        matching protectionSpace: BrowserHTTPAuthenticationProtectionSpace,
        in spaceID: UUID
    ) async throws -> [CredentialDescriptor]
    /// The Space's descriptors, as `descriptors(in:)` answers them, with what
    /// each login keeps beside its password.
    func inventory(in spaceID: UUID) async throws -> CredentialInventory

    func credential(id: UUID, in spaceID: UUID) async throws -> BrowserCredential?
    /// Every readable login of the Space with its password, notes and code,
    /// read together for an import to compare or an export to carry.
    func records(in spaceID: UUID) async throws -> [CredentialVaultRecord]
    func save(_ credential: BrowserCredential, in spaceID: UUID) async throws
    func delete(id: UUID, in spaceID: UUID) async throws
    func deleteAll(in spaceID: UUID) async throws

    /// The notes and code the login `id` keeps beside its password, or nil
    /// when it keeps none.
    func extras(id: UUID, in spaceID: UUID) async throws -> BrowserCredentialExtras?
    /// Keeps `extras` beside the password of the login `descriptor`
    /// describes, which must be saved; empty extras remove what it kept.
    func saveExtras(_ extras: BrowserCredentialExtras, for descriptor: CredentialDescriptor, in spaceID: UUID)
        async throws
}

extension CredentialVault {
    // MARK: - Actions - Reading

    func inventory(in spaceID: UUID) async throws -> CredentialInventory {
        CredentialInventory(descriptors: try await descriptors(in: spaceID))
    }

    func records(in spaceID: UUID) async throws -> [CredentialVaultRecord] {
        var records: [CredentialVaultRecord] = []
        for descriptor in try await descriptors(in: spaceID) {
            guard let credential = try await credential(id: descriptor.id, in: spaceID) else { continue }
            records.append(
                CredentialVaultRecord(
                    credential: credential, extras: try await extras(id: descriptor.id, in: spaceID) ?? .empty))
        }
        return records
    }

    // MARK: - Actions - Moving

    /// Saves every credential the Space `source` keeps into the Space
    /// `destination`'s, each with its identity and companion extras (notes and
    /// TOTP setup key), leaving the source's in place. Copying again after an
    /// interruption skips credentials already copied so it never replaces an
    /// edit made to a copy since, while still restoring missing companion
    /// extras so TOTP-only logins keep their secret.
    func copyAll(from source: UUID, to destination: UUID) async throws {
        let copied = Set(try await descriptors(in: destination).map(\.id))
        for descriptor in try await descriptors(in: source) {
            if !copied.contains(descriptor.id) {
                guard let credential = try await credential(id: descriptor.id, in: source) else { continue }
                let moved = credential.moved(to: destination)
                try await save(moved, in: destination)
                if let extras = try await extras(id: descriptor.id, in: source), !extras.isEmpty {
                    try await saveExtras(extras, for: moved.descriptor, in: destination)
                }
            } else if let sourceExtras = try await extras(id: descriptor.id, in: source),
                !sourceExtras.isEmpty,
                try await extras(id: descriptor.id, in: destination) == nil,
                let existing = try await credential(id: descriptor.id, in: destination)
            {
                try await saveExtras(sourceExtras, for: existing.descriptor, in: destination)
            }
        }
    }
}
