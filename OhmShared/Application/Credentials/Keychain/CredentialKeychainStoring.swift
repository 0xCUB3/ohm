protocol CredentialKeychainStoring: Sendable {
    /// The services that hold anything and start with `prefix`.
    func services(withPrefix prefix: String) async throws -> [String]
    func descriptorItems(in service: String) async throws -> [CredentialKeychainDescriptorItem]
    func items(in service: String) async throws -> [CredentialKeychainItem]
    func item(account: String, in service: String) async throws -> CredentialKeychainItem?
    func upsert(_ item: CredentialKeychainItem, in service: String) async throws
    /// Deletes what the account has, on this device and in iCloud.
    func delete(account: String, in service: String) async throws
    /// Deletes this very item, and not one under the same account that is in
    /// iCloud where this one isn't.
    func remove(_ item: CredentialKeychainItem, in service: String) async throws
}
