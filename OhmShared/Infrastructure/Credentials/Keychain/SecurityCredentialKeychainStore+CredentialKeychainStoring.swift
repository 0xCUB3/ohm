import Foundation
import Security

extension SecurityCredentialKeychainStore: CredentialKeychainStoring {
    func services(withPrefix prefix: String) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) { [self] in
            var query = baseQuery()
            query[kSecMatchLimit] = kSecMatchLimitAll
            query[kSecReturnAttributes] = true
            let found = try copyMatching(query)
            let items = found as? [NSDictionary] ?? [found as? NSDictionary].compactMap { $0 }
            return Set(items.compactMap { $0[kSecAttrService] as? String }.filter { $0.hasPrefix(prefix) }).sorted()
        }.value
    }

    func descriptorItems(
        in service: String
    ) async throws -> [CredentialKeychainDescriptorItem] {
        try await Task.detached(priority: .userInitiated) { [self] in
            var query = baseQuery(service: service)
            query[kSecMatchLimit] = kSecMatchLimitAll
            query[kSecReturnAttributes] = true

            let result = try copyMatching(query)
            guard let result else { return [] }

            if let dictionaries = result as? [NSDictionary] {
                return dictionaries.compactMap(decodeDescriptorItem)
            }
            if let dictionary = result as? NSDictionary {
                return [dictionary].compactMap(decodeDescriptorItem)
            }
            throw SecurityCredentialKeychainError.unexpectedResult
        }.value
    }

    func items(in service: String) async throws -> [CredentialKeychainItem] {
        try items(matching: baseQuery(service: service))
    }

    func items(account: String, in service: String) async throws -> [CredentialKeychainItem] {
        try items(matching: baseQuery(service: service, account: account))
    }

    private func items(matching query: [CFString: Any]) throws -> [CredentialKeychainItem] {
        var query = query
        query[kSecMatchLimit] = kSecMatchLimitAll
        query[kSecReturnAttributes] = true
        query[kSecReturnData] = true

        let result = try copyMatching(query)
        guard let result else { return [] }

        if let dictionaries = result as? [NSDictionary] {
            return dictionaries.compactMap(decodeItem)
        }
        if let dictionary = result as? NSDictionary {
            return [dictionary].compactMap(decodeItem)
        }
        throw SecurityCredentialKeychainError.unexpectedResult
    }

    /// One update is one step, so no stop leaves the account without its
    /// password.
    func upsert(
        _ item: CredentialKeychainItem,
        in service: String
    ) async throws {
        let attributes: [CFString: Any] = [
            kSecAttrGeneric: item.metadata,
            kSecValueData: item.secret,
            kSecAttrLabel: Self.itemLabel,
            kSecAttrAccessible: Self.accessibility(for: item, in: service),
        ]
        var query = baseQuery(service: service, account: item.account)
        query[kSecAttrSynchronizable] = item.isSynchronizable
        let status = client.update(query, attributes: attributes)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            try add(item, in: service)
        default:
            throw SecurityCredentialKeychainError.status(status)
        }
    }

    func delete(account: String, in service: String) async throws {
        try delete(baseQuery(service: service, account: account))
    }

    func remove(_ item: CredentialKeychainItem, in service: String) async throws {
        var query = baseQuery(service: service, account: item.account)
        query[kSecAttrSynchronizable] = item.isSynchronizable
        try delete(query)
    }

    private func add(
        _ item: CredentialKeychainItem,
        in service: String
    ) throws {
        var attributes = baseQuery(service: service, account: item.account)
        attributes[kSecAttrGeneric] = item.metadata
        attributes[kSecValueData] = item.secret
        attributes[kSecAttrLabel] = Self.itemLabel
        attributes[kSecAttrAccessible] = Self.accessibility(for: item, in: service)
        attributes[kSecAttrSynchronizable] = item.isSynchronizable

        let status = client.add(attributes)
        guard status == errSecSuccess else {
            throw SecurityCredentialKeychainError.status(status)
        }
    }

    private static func accessibility(for item: CredentialKeychainItem, in service: String) -> CFString {
        if !item.isSynchronizable, service.hasSuffix("-passkeys") {
            return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        return kSecAttrAccessibleWhenUnlocked
    }

    private func delete(_ query: [CFString: Any]) throws {
        let status = client.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecurityCredentialKeychainError.status(status)
        }
    }

    private func baseQuery(
        service: String? = nil,
        account: String? = nil
    ) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrSynchronizable: kSecAttrSynchronizableAny,
            kSecUseDataProtectionKeychain: true,
        ]
        if let service { query[kSecAttrService] = service }
        if let account {
            query[kSecAttrAccount] = account
        }
        return query
    }

    private func copyMatching(
        _ query: [CFString: Any]
    ) throws -> CFTypeRef? {
        let response = client.copyMatching(query)
        switch response.status {
        case errSecSuccess:
            return response.result
        case errSecItemNotFound:
            return nil
        default:
            throw SecurityCredentialKeychainError.status(response.status)
        }
    }

    /// Nil for an item no build of Ohm wrote, which keeps none of the others
    /// back.
    private func decodeItem(_ dictionary: NSDictionary) -> CredentialKeychainItem? {
        guard let item = decodeDescriptorItem(dictionary), let secret = dictionary[kSecValueData] as? Data else {
            return nil
        }
        return CredentialKeychainItem(
            account: item.account, metadata: item.metadata, secret: secret, isSynchronizable: item.isSynchronizable)
    }

    private func decodeDescriptorItem(_ dictionary: NSDictionary) -> CredentialKeychainDescriptorItem? {
        guard let account = dictionary[kSecAttrAccount] as? String else { return nil }
        return CredentialKeychainDescriptorItem(
            account: account, metadata: dictionary[kSecAttrGeneric] as? Data ?? Data(),
            isSynchronizable: (dictionary[kSecAttrSynchronizable] as? NSNumber)?.boolValue ?? false)
    }
}
