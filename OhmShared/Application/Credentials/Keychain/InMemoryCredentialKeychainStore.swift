/// Keychain items held in memory, for launches that keep nothing.
actor InMemoryCredentialKeychainStore: CredentialKeychainStoring {
    private var services: [String: [String: CredentialKeychainItem]] = [:]

    func descriptorItems(in service: String) -> [CredentialKeychainDescriptorItem] {
        services[service, default: [:]].values.map {
            CredentialKeychainDescriptorItem(
                account: $0.account, metadata: $0.metadata, isSynchronizable: $0.isSynchronizable)
        }
    }

    func items(in service: String) -> [CredentialKeychainItem] {
        Array(services[service, default: [:]].values)
    }

    func item(account: String, in service: String) -> CredentialKeychainItem? {
        services[service]?[account]
    }

    func upsert(_ item: CredentialKeychainItem, in service: String) {
        services[service, default: [:]][item.account] = item
    }

    func delete(account: String, in service: String) {
        services[service]?[account] = nil
    }

    func deleteAll(in service: String) {
        services[service] = nil
    }
}
