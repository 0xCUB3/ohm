import Foundation

/// How many secrets are saved and where, which tells whether syncing works
/// without telling anything about them. It counts what is behind a lock too.
struct SavedSecretCounts: Equatable, Sendable {
    // MARK: - Types

    struct Count: Equatable, Sendable {
        var saved = 0
        var inICloud = 0
        /// The items this build can't read, which are among none of the others.
        var unreadable = 0

        var reply: [String: Int] { ["saved": saved, "inICloud": inICloud, "unreadable": unreadable] }
    }

    // MARK: - Variables

    var passwords = Count()
    var codes = Count()
    var passkeys = Count()

    private var all: [Count] { [passwords, codes, passkeys] }

    /// The counts in one line for the person.
    var summary: String {
        let kinds = [
            String(localized: "\(passwords.saved) passwords"), String(localized: "\(codes.saved) codes"),
            String(localized: "\(passkeys.saved) passkeys"),
        ].formatted()
        let here = all.reduce(0) { $0 + $1.saved - $1.inICloud }
        let unreadable = all.reduce(0) { $0 + $1.unreadable }
        return [
            here == 0
                ? String(localized: "\(kinds), all in iCloud.")
                : String(localized: "\(kinds), \(here) of them only on this device."),
            unreadable == 0 ? nil : String(localized: "\(unreadable) can’t be read."),
        ].compactMap(\.self).joined(separator: " ")
    }

    // MARK: - Actions - Counting

    /// Counts what `store` holds, reading no secret. Throws where the Keychain
    /// itself doesn't answer.
    static func read(
        from store: any CredentialKeychainStoring, prefix: String = CredentialKeychainNamespace.productionPrefix
    ) async throws -> SavedSecretCounts {
        let codec = CredentialKeychainCodec()
        var counts = SavedSecretCounts()
        let logins = CredentialLibrary(store: store, prefix: prefix, shelf: .logins)
        let items = try await store.descriptorItems(in: logins.service)
        counts.passwords.unreadable = items.count { (try? codec.descriptor(from: $0)) == nil }
        let entries = logins.settled(items).filter {
            (try? codec.descriptor(from: $0.current.item))?.scope.provider == nil
        }
        counts.passwords.saved = entries.count
        counts.passwords.inICloud = entries.count(where: \.current.item.isSynchronizable)
        let owners = Set(entries.map(\.current.item.account))
        var codes: [String: Bool] = [:]
        for item in try await store.descriptorItems(in: logins.companionService ?? "") {
            guard let summary = codec.extrasSummary(from: item)?.summary else {
                counts.codes.unreadable += 1
                continue
            }
            guard summary.hasCode, owners.contains(item.account) else { continue }
            codes[item.account] = codes[item.account] == true || item.isSynchronizable
        }
        counts.codes.saved = codes.count
        counts.codes.inICloud = codes.values.count(where: \.self)
        let passkeys = CredentialLibrary(store: store, prefix: prefix, shelf: .passkeys)
        let keys = try await store.descriptorItems(in: passkeys.service)
        counts.passkeys.unreadable = keys.count { passkeys.shelf.label($0.account, $0.metadata) == nil }
        let kept = passkeys.settled(keys)
        counts.passkeys.saved = kept.count
        counts.passkeys.inICloud = kept.count(where: \.current.item.isSynchronizable)
        return counts
    }
}
