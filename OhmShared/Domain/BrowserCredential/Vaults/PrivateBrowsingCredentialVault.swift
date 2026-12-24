import Foundation

actor PrivateBrowsingCredentialVault: CredentialVault {
    func lookAgain() async {}

    func descriptors() async throws -> [CredentialDescriptor] { [] }

    func descriptors(matching origin: CredentialOrigin) async throws -> [CredentialDescriptor] { [] }

    func providerSignIns(matching origin: CredentialOrigin) async throws -> [CredentialDescriptor] { [] }

    func descriptors(
        matching protectionSpace: BrowserHTTPAuthenticationProtectionSpace
    ) async throws -> [CredentialDescriptor] { [] }

    func inventory() async throws -> CredentialInventory { CredentialInventory(descriptors: []) }

    func homes() async throws -> [UUID: UUID] { [:] }

    func credential(id: UUID) async throws -> BrowserCredential? { nil }

    func earlier(than id: UUID) async throws -> [BrowserCredential] { [] }

    func records() async throws -> [CredentialVaultRecord] { [] }

    func save(_ credential: BrowserCredential) async throws {
        throw CredentialVaultError.unavailableInPrivateBrowsing
    }

    func noteUse(of id: UUID, at date: Date) async throws {}

    func delete(id: UUID) async throws {}

    func extras(id: UUID) async throws -> BrowserCredentialExtras? { nil }

    func saveExtras(_ extras: BrowserCredentialExtras, for descriptor: CredentialDescriptor) async throws {
        throw CredentialVaultError.unavailableInPrivateBrowsing
    }
}
