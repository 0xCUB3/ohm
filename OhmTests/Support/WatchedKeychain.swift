import Foundation

@testable import Ohm

/// Keychain items in memory that remembers what it was asked, and does what a test wants as each item is
/// written, which may be to fail.
actor WatchedKeychain: CredentialKeychainStoring {
    // MARK: - Types

    struct Request: Equatable {
        enum Call { case descriptorItems, items, item, upsert }

        let call: Call
        let service: String
        var account: String?
    }

    // MARK: - Variables

    private(set) var requests: [Request] = []
    private let items = InMemoryCredentialKeychainStore()
    private var writes = 0
    private var onWrite: (@Sendable (_ number: Int) async throws -> Void)?

    // MARK: - Actions - Watching

    /// Runs `action` before each write from now on, which it counts from one.
    func onWrite(_ action: (@Sendable (_ number: Int) async throws -> Void)?) {
        writes = 0
        onWrite = action
    }

    // MARK: - Actions - Items

    func descriptorItems(in service: String) async -> [CredentialKeychainDescriptorItem] {
        requests.append(Request(call: .descriptorItems, service: service))
        return await items.descriptorItems(in: service)
    }

    func items(in service: String) async -> [CredentialKeychainItem] {
        requests.append(Request(call: .items, service: service))
        return await items.items(in: service)
    }

    func items(account: String, in service: String) async -> [CredentialKeychainItem] {
        requests.append(Request(call: .item, service: service, account: account))
        return await items.items(account: account, in: service)
    }

    func upsert(_ item: CredentialKeychainItem, in service: String) async throws {
        requests.append(Request(call: .upsert, service: service))
        writes += 1
        try await onWrite?(writes)
        await items.upsert(item, in: service)
    }

    func delete(account: String, in service: String) async { await items.delete(account: account, in: service) }

    func services(withPrefix prefix: String) async -> [String] { await items.services(withPrefix: prefix) }

    func remove(_ item: CredentialKeychainItem, in service: String) async { await items.remove(item, in: service) }
}
