import Foundation

/// Ohm's saved passwords in the Keychain, in one library every Space uses.
/// Listing leaves out an item that no longer reads back, so one bad item never
/// makes the rest unreadable, and nothing removes it. Writes take turns: the
/// actor answers other calls while a write waits on the Keychain, and a write
/// never reads or restores over what another is halfway through changing. What a
/// login keeps beside its password, its notes and code key, lives in a companion
/// item under the login's own account, which goes with it.
actor KeychainCredentialVault: CredentialVault {
    // MARK: - Variables

    private let store: any CredentialKeychainStoring
    private let service: String
    private let extrasService: String
    private let locks: CredentialSpaceLocks
    /// Brings in what earlier builds filed under Spaces.
    private let move: CredentialLibraryMove
    private let codec = CredentialKeychainCodec()
    /// Whether passwords saved for each origin fill a page at the first, in
    /// order, which the core answers in production.
    private let fills: @Sendable (CredentialOrigin, [CredentialOrigin]) throws -> [Bool]
    /// Whether a write holds the vault, and the writes waiting their turn.
    private var isWriting = false
    private var waitingWrites: [CheckedContinuation<Void, Never>] = []

    // MARK: - Initializers

    init(
        store: any CredentialKeychainStoring,
        servicePrefix: String = CredentialKeychainNamespace.productionPrefix,
        locks: @escaping CredentialSpaceLocks = { _ in [:] },
        fills: @escaping @Sendable (CredentialOrigin, [CredentialOrigin]) throws -> [Bool] = { page, saved in
            saved.map { $0 == page }
        }
    ) {
        self.store = store
        self.locks = locks
        self.fills = fills
        service = CredentialKeychainNamespace.service(prefix: servicePrefix)
        extrasService = CredentialKeychainNamespace.extrasService(prefix: servicePrefix)
        move = CredentialLibraryMove(
            CredentialLibraryMigration(store: store, prefix: servicePrefix, shelf: .logins, locks: locks))
    }

    /// A vault that keeps its passwords in memory, for launches and windows
    /// that save nothing.
    static func inMemory() -> KeychainCredentialVault {
        KeychainCredentialVault(store: InMemoryCredentialKeychainStore(), servicePrefix: "memory")
    }

    // MARK: - Actions - Reading

    func descriptors() async throws -> [CredentialDescriptor] {
        try await shownDescriptors().sorted(by: Self.descriptorOrder)
    }

    func descriptors(matching origin: CredentialOrigin) async throws -> [CredentialDescriptor] {
        try filling(origin, from: await shownDescriptors().filter { $0.scope == .webForm })
            .sorted(by: Self.descriptorOrder)
    }

    func providerSignIns(matching origin: CredentialOrigin) async throws -> [CredentialDescriptor] {
        try filling(origin, from: await shownDescriptors().filter { $0.scope.provider != nil })
            .sorted(by: Self.descriptorOrder)
    }

    func descriptors(
        matching protectionSpace: BrowserHTTPAuthenticationProtectionSpace
    ) async throws -> [CredentialDescriptor] {
        try filling(
            protectionSpace.origin,
            from: await shownDescriptors().filter { $0.scope == protectionSpace.credentialScope }
        )
        .sorted(by: Self.descriptorOrder)
    }

    func inventory() async throws -> CredentialInventory {
        let descriptors = try await descriptors()
        let shown = Set(descriptors.map(\.id))
        var extras: [UUID: BrowserCredentialExtrasSummary] = [:]
        for item in try await store.descriptorItems(in: extrasService) {
            guard let owned = codec.extrasSummary(from: item), shown.contains(owned.ownerID) else { continue }
            extras[owned.ownerID] = owned.summary
        }
        return CredentialInventory(descriptors: descriptors, extras: extras)
    }

    func homes() async throws -> [UUID: UUID] {
        await move.finish()
        return try await store.descriptorItems(in: service).reduce(into: [:]) { homes, item in
            if let login = try? codec.descriptor(from: item) { homes[login.id] = login.spaceID }
        }
    }

    func credential(id: UUID) async throws -> BrowserCredential? {
        await move.finish()
        guard let item = try await store.item(account: codec.account(for: id), in: service) else { return nil }
        let credential = try codec.credential(from: item, expectedID: id)
        return try await shown([credential.descriptor]).isEmpty ? nil : credential
    }

    /// Two reads of the Keychain for everything, where asking for each login by
    /// itself takes two for every one.
    func records() async throws -> [CredentialVaultRecord] {
        await move.finish()
        let companions = Dictionary(
            try await store.items(in: extrasService).map { ($0.account, $0) }
        ) { first, _ in first }
        let records = try await store.items(in: service).compactMap { item -> CredentialVaultRecord? in
            guard let descriptor = try? codec.descriptor(from: item),
                let credential = try? codec.credential(from: item, expectedID: descriptor.id)
            else { return nil }
            let extras = companions[item.account].flatMap { codec.extras(from: $0, expectedID: descriptor.id) }
            return CredentialVaultRecord(credential: credential, extras: extras ?? .empty)
        }
        let shown = Set(try await shown(records.map(\.credential.descriptor)).map(\.id))
        return records.filter { shown.contains($0.credential.descriptor.id) }
            .sorted { Self.descriptorOrder($0.credential.descriptor, $1.credential.descriptor) }
    }

    // MARK: - Actions - Writing

    func save(_ credential: BrowserCredential) async throws {
        let item = try codec.item(for: credential)
        await move.finish()
        try await writing { try await store.upsert(item, in: service) }
    }

    func delete(id: UUID) async throws {
        let account = codec.account(for: id)
        await move.finish()
        try await writing {
            // What older builds on other devices still read goes first, so
            // nothing brings the login back from there.
            try await move.migration.forget(id)
            try await store.delete(account: account, in: service)
            try await store.delete(account: account, in: extrasService)
        }
    }

    // MARK: - Actions - Extras

    func extras(id: UUID) async throws -> BrowserCredentialExtras? {
        await move.finish()
        guard let item = try await store.item(account: codec.account(for: id), in: extrasService) else { return nil }
        guard let extras = codec.extras(from: item, expectedID: id) else {
            throw CredentialVaultError.malformedStoredCredential
        }
        return try await credential(id: id) == nil ? nil : extras
    }

    func saveExtras(_ extras: BrowserCredentialExtras, for descriptor: CredentialDescriptor) async throws {
        let item = extras.isEmpty ? nil : try codec.extrasItem(for: extras, of: descriptor)
        await move.finish()
        try await writing {
            // Extras belong to a saved login; the login is read again here so a
            // deletion that just finished never leaves an orphan behind.
            guard let login = try await store.item(account: codec.account(for: descriptor.id), in: service),
                (try? codec.descriptor(from: login)) != nil
            else {
                throw CredentialVaultError.missingCredential
            }
            if let item {
                try await store.upsert(
                    CredentialKeychainItem(
                        account: item.account, metadata: item.metadata, secret: item.secret,
                        isSynchronizable: login.isSynchronizable),
                    in: extrasService)
            } else {
                try await store.delete(account: codec.account(for: descriptor.id), in: extrasService)
            }
        }
    }

    // MARK: - Actions - Turns

    /// Runs `write` once no other write holds the vault, holding it until
    /// `write` ends, when the write that waited longest takes it.
    private func writing<Result>(_ write: () async throws -> Result) async rethrows -> Result {
        if isWriting {
            await withCheckedContinuation { waitingWrites.append($0) }
        } else {
            isWriting = true
        }
        defer {
            if waitingWrites.isEmpty {
                isWriting = false
            } else {
                waitingWrites.removeFirst().resume()
            }
        }
        return try await write()
    }

    // MARK: - Actions - Items

    /// The logins that read back and aren't behind a lock now.
    private func shownDescriptors() async throws -> [CredentialDescriptor] {
        await move.finish()
        return try await shown(store.descriptorItems(in: service).compactMap { try? codec.descriptor(from: $0) })
    }

    private func shown(_ descriptors: [CredentialDescriptor]) async throws -> [CredentialDescriptor] {
        let locks = await locks(Set(descriptors.map(\.spaceID)))
        return descriptors.filter { locks[$0.spaceID] != .locked }
    }

    /// The descriptors among `descriptors` whose passwords fill a page at
    /// `origin`: those saved for it, and those whose origin the core reads as
    /// it, such as an IP address an earlier import kept in another spelling.
    private func filling(
        _ origin: CredentialOrigin,
        from descriptors: [CredentialDescriptor]
    ) throws -> [CredentialDescriptor] {
        // Each site a login names is asked about, the one it was saved for and
        // the ones the person added.
        let others = descriptors.filter { !$0.origins.contains(origin) }
            .flatMap { descriptor in descriptor.origins.map { (descriptor.id, $0) } }
        let othersFill: [Bool]
        do {
            othersFill = try fills(origin, others.map(\.1))
        } catch Rejection.invalidCredentialOrigin {
            // No page has such an origin, but if one did, its own passwords still fill it.
            othersFill = []
        }
        let filling = Set(zip(others, othersFill).filter(\.1).map(\.0.0))
        return descriptors.filter { $0.origins.contains(origin) || filling.contains($0.id) }
    }

    private static func descriptorOrder(
        _ lhs: CredentialDescriptor,
        _ rhs: CredentialDescriptor
    ) -> Bool {
        let usernameOrder = lhs.username.localizedCaseInsensitiveCompare(rhs.username)
        if usernameOrder != .orderedSame {
            return usernameOrder == .orderedAscending
        }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
