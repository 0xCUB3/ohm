/// Where secrets are kept. An account may have two items at once, one on this
/// device alone and one in iCloud, and each write names the one it means.
protocol CredentialKeychainStoring: Sendable {
    /// The services that hold anything and start with `prefix`.
    func services(withPrefix prefix: String) async throws -> [String]
    func descriptorItems(in service: String) async throws -> [CredentialKeychainDescriptorItem]
    func items(in service: String) async throws -> [CredentialKeychainItem]
    func items(account: String, in service: String) async throws -> [CredentialKeychainItem]
    /// Changes the account's item that is, or isn't, in iCloud as `item` is,
    /// or adds it. The other one stays as it is.
    func upsert(_ item: CredentialKeychainItem, in service: String) async throws
    /// Deletes what the account has, on this device and in iCloud.
    func delete(account: String, in service: String) async throws
    /// Deletes this very item, and not one under the same account that is in
    /// iCloud where this one isn't.
    func remove(_ item: CredentialKeychainItem, in service: String) async throws
}
