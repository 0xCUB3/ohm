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

    private let library: CredentialLibrary
    private let uses: CredentialUses
    private let locks: CredentialSpaceLocks
    /// Whether what is saved goes to iCloud.
    private let syncs: @Sendable () -> Bool
    /// Brings in what earlier builds filed under Spaces, and takes what only
    /// this device has into iCloud.
    private let move: CredentialLibraryMove
    /// Told as anything saved here changed.
    private let changed: @Sendable () -> Void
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
        syncs: @escaping @Sendable () -> Bool = { false },
        changed: @escaping @Sendable () -> Void = {},
        fills: @escaping @Sendable (CredentialOrigin, [CredentialOrigin]) throws -> [Bool] = { page, saved in
            saved.map { $0 == page }
        }
    ) {
        self.locks = locks
        self.syncs = syncs
        self.changed = changed
        self.fills = fills
        library = CredentialLibrary(store: store, prefix: servicePrefix, shelf: .logins)
        uses = CredentialUses(store: store, prefix: servicePrefix)
        move = CredentialLibraryMove(library, locks: locks, syncs: syncs)
    }

    /// A vault that keeps its passwords in memory, for launches and windows
    /// that save nothing.
    static func inMemory() -> KeychainCredentialVault {
        KeychainCredentialVault(store: InMemoryCredentialKeychainStore(), servicePrefix: "memory")
    }

    // MARK: - Actions - Reading

    func lookAgain() async { await move.lookAgain() }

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
        for item in try await companions() {
            guard let owned = codec.extrasSummary(from: item), shown.contains(owned.ownerID) else { continue }
            extras[owned.ownerID] = owned.summary
        }
        return CredentialInventory(descriptors: descriptors, extras: extras)
    }

    func homes() async throws -> [UUID: UUID] {
        await move.finish()
        return try await library.entries().reduce(into: [:]) { $0[$1.current.label.id] = $1.current.label.spaceID }
    }

    func credential(id: UUID) async throws -> BrowserCredential? {
        await move.finish()
        guard let item = try await library.item(id) else { return nil }
        let credential = try codec.credential(from: item, expectedID: id)
        guard let shown = await shown([credential.descriptor]).first else { return nil }
        return BrowserCredential(descriptor: shown, password: credential.password)
    }

    func earlier(than id: UUID) async throws -> [BrowserCredential] {
        await move.finish()
        var found: [BrowserCredential] = []
        var passwords = Set([try await credential(id: id)?.password])
        let entry = try await library.shown(under: locks).first { $0.current.label.id == id }
        for copy in entry?.earlier ?? [] {
            guard let item = try await library.item(copy.label.id),
                let credential = try? codec.credential(from: item, expectedID: copy.label.id)
            else { continue }
            if passwords.insert(credential.password).inserted { found.append(credential) }
        }
        return found
    }

    /// Two reads of the Keychain for everything, where asking for each login by
    /// itself takes two for every one.
    func records() async throws -> [CredentialVaultRecord] {
        await move.finish()
        let companionsByAccount = Dictionary(
            grouping: library.companionService == nil ? [] : try await library.store.items(in: extrasService),
            by: \.account)
        let itemsByAccount = Dictionary(grouping: try await library.store.items(in: library.service), by: \.account)
        func credential(_ copy: CredentialLibrary.Entry.Copy) -> CredentialVaultRecord? {
            guard
                let item = itemsByAccount[copy.item.account]?.first(where: {
                    $0.isSynchronizable == copy.item.isSynchronizable
                }), let credential = try? codec.credential(from: item, expectedID: copy.label.id)
            else { return nil }
            let beside = companionsByAccount[item.account] ?? []
            let extras = (beside.first { $0.isSynchronizable == item.isSynchronizable } ?? beside.first)
                .flatMap { codec.extras(from: $0, expectedID: copy.label.id) }
            return CredentialVaultRecord(credential: credential, extras: extras ?? .empty)
        }
        return try await library.shown(under: locks).compactMap { entry -> CredentialVaultRecord? in
            var record = credential(entry.current)
            var passwords = Set([record?.credential.password])
            record?.earlier = entry.earlier.compactMap { credential($0)?.credential }
                .filter { passwords.insert($0.password).inserted }
            return record
        }
        .sorted { Self.descriptorOrder($0.credential.descriptor, $1.credential.descriptor) }
    }

    // MARK: - Actions - Writing

    func save(_ credential: BrowserCredential) async throws {
        // One that would not read back is refused before anything is written.
        _ = try codec.item(for: credential)
        await move.finish()
        try await writing {
            var credential = credential
            let id = credential.descriptor.id
            let earlier = try await library.entries().first { $0.current.label.id == id }?.earlier ?? []
            credential.descriptor.isSynchronizable = try await library.isInICloud(id, syncs: syncs())
            let item = try codec.item(for: credential)
            try await library.put(item, in: library.service)
            // What it was before goes along to its new name and sites, or it would show as a login of its own.
            let subject = library.shelf.label(item.account, item.metadata)?.subject
            for copy in earlier where copy.label.subject != subject {
                guard let item = try await library.item(copy.label.id),
                    var before = try? codec.credential(from: item, expectedID: copy.label.id)
                else { continue }
                before.descriptor.username = credential.descriptor.username
                before.descriptor.sites = credential.descriptor.origins.filter { $0 != before.descriptor.origin }
                try await library.put(codec.item(for: before), in: library.service)
            }
        }
    }

    func noteUse(of id: UUID, at date: Date) async throws {
        try await uses.note(CredentialUses.Use(at: date), of: id)
        changed()
    }

    func delete(id: UUID) async throws {
        await move.finish()
        try await writing { try await library.delete(id, forgetting: move.migration, uses: uses) }
    }

    // MARK: - Actions - Extras

    func extras(id: UUID) async throws -> BrowserCredentialExtras? {
        await move.finish()
        guard let login = try await library.item(id), let item = try await library.companion(of: login) else {
            return nil
        }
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
            guard let login = try await library.item(descriptor.id), (try? codec.descriptor(from: login)) != nil else {
                throw CredentialVaultError.missingCredential
            }
            guard let item else {
                return try await library.store.delete(account: login.account, in: extrasService)
            }
            try await library.put(
                CredentialKeychainItem(
                    account: item.account, metadata: item.metadata, secret: item.secret,
                    isSynchronizable: login.isSynchronizable), in: extrasService)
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
        let result = try await write()
        changed()
        return result
    }

    // MARK: - Actions - Items

    private var extrasService: String { library.companionService ?? "" }

    private func companions() async throws -> [CredentialKeychainDescriptorItem] {
        try await library.store.descriptorItems(in: extrasService)
    }

    /// The logins that read back and aren't behind a lock now.
    private func shownDescriptors() async throws -> [CredentialDescriptor] {
        await move.finish()
        let descriptors = try await library.shown(under: locks).compactMap { try? codec.descriptor(from: $0.current.item) }
        return await withUses(descriptors)
    }

    /// Those of `descriptors` that aren't behind a lock now, with when this
    /// device last used each.
    private func shown(_ descriptors: [CredentialDescriptor]) async -> [CredentialDescriptor] {
        let locks = await locks(Set(descriptors.map(\.spaceID)))
        return await withUses(descriptors.filter { locks[$0.spaceID] != .locked })
    }

    private func withUses(_ descriptors: [CredentialDescriptor]) async -> [CredentialDescriptor] {
        guard !descriptors.isEmpty else { return [] }
        let uses = await uses.all()
        return descriptors.map { descriptor in
            var descriptor = descriptor
            descriptor.lastUsedAt = [descriptor.lastUsedAt, uses[descriptor.id]?.at].compactMap(\.self).max()
            return descriptor
        }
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
