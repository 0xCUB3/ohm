/// Keychain items held in memory, for launches that keep nothing.
actor InMemoryCredentialKeychainStore: CredentialKeychainStoring {
    private struct Key: Hashable {
        let account: String
        let isSynchronizable: Bool
    }

    private var services: [String: [Key: CredentialKeychainItem]] = [:]

    func services(withPrefix prefix: String) -> [String] {
        services.filter { $0.key.hasPrefix(prefix) && !$0.value.isEmpty }.map(\.key)
    }

    func descriptorItems(in service: String) -> [CredentialKeychainDescriptorItem] {
        services[service, default: [:]].values.map {
            CredentialKeychainDescriptorItem(
                account: $0.account, metadata: $0.metadata, isSynchronizable: $0.isSynchronizable)
        }
    }

    func items(in service: String) -> [CredentialKeychainItem] {
        Array(services[service, default: [:]].values)
    }

    func items(account: String, in service: String) -> [CredentialKeychainItem] {
        [true, false].compactMap { services[service]?[Key(account: account, isSynchronizable: $0)] }
    }

    func upsert(_ item: CredentialKeychainItem, in service: String) {
        services[service, default: [:]][Key(account: item.account, isSynchronizable: item.isSynchronizable)] = item
    }

    func delete(account: String, in service: String) {
        for isSynchronizable in [true, false] {
            services[service]?[Key(account: account, isSynchronizable: isSynchronizable)] = nil
        }
    }

    func remove(_ item: CredentialKeychainItem, in service: String) {
        services[service]?[Key(account: item.account, isSynchronizable: item.isSynchronizable)] = nil
    }
}
