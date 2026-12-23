import Foundation

// MARK: - Suggestion Loading

extension BrowserStore {
    func credentialSuggestions(
        for origin: CredentialOrigin,
        in spaceID: UUID
    ) async throws -> [CredentialDescriptor] {
        guard let url = URL(string: origin.description) else {
            throw CredentialVaultError.invalidOrigin
        }
        return try await credentialSuggestions(for: url, in: spaceID)
    }
}

// MARK: - Lookup

extension BrowserStore {
    /// The passwords the Space's group keeps, with what each keeps beside it:
    /// one read of each vault.
    func savedCredentialInventory(in spaceID: UUID) async throws -> CredentialInventory {
        _ = try requireSpace(spaceID)
        var descriptors: [CredentialDescriptor] = []
        var extras: [UUID: BrowserCredentialExtrasSummary] = [:]
        for vault in credentialSpaceIDs(of: spaceID) {
            let inventory = try await credentialVault.inventory(in: vault)
            descriptors += inventory.descriptors
            extras.merge(inventory.extras) { kept, _ in kept }
        }
        return CredentialInventory(descriptors: descriptors, extras: extras)
    }

    /// Every login the Space's group keeps, secrets included, for an import
    /// to compare against or an export the device owner allowed.
    func credentialRecords(in spaceID: UUID) async throws -> [CredentialVaultRecord] {
        _ = try requireSpace(spaceID)
        var records: [CredentialVaultRecord] = []
        for vault in credentialSpaceIDs(of: spaceID) { records += try await credentialVault.records(in: vault) }
        return records
    }

    /// The notes and code the login `id` keeps, from whichever vault of the
    /// Space's group keeps it, or nil when it keeps none.
    func credentialExtras(id: UUID, in spaceID: UUID) async throws -> BrowserCredentialExtras? {
        _ = try requireSpace(spaceID)
        for vault in credentialSpaceIDs(of: spaceID) {
            if let extras = try await credentialVault.extras(id: id, in: vault) { return extras }
        }
        return nil
    }

    func credentialSuggestions(
        for url: URL,
        in spaceID: UUID
    ) async throws -> [CredentialDescriptor] {
        _ = try requireSpace(spaceID)
        let origin = CredentialOrigin(url: url)
        guard try credentialAccess(.fill, in: spaceID, origin: origin).refusal == nil else { return [] }
        guard let origin else {
            throw CredentialVaultError.invalidOrigin
        }
        return try await groupDescriptors(of: spaceID) {
            try await credentialVault.descriptors(matching: origin, in: $0)
        }
    }

    /// The accounts from elsewhere that sign in to a page at `origin`, under
    /// the rules its passwords fill by.
    func providerSignIns(for origin: CredentialOrigin, in spaceID: UUID) async throws -> [CredentialDescriptor] {
        _ = try requireSpace(spaceID)
        guard try credentialAccess(.fill, in: spaceID, origin: origin).refusal == nil else { return [] }
        return try await groupDescriptors(of: spaceID) {
            try await credentialVault.providerSignIns(matching: origin, in: $0)
        }
    }

    /// The password `id` names among the ones the Space's group keeps.
    func credential(id: UUID, in spaceID: UUID) async throws -> BrowserCredential? {
        _ = try requireSpace(spaceID)
        for vault in credentialSpaceIDs(of: spaceID) {
            if let credential = try await credentialVault.credential(id: id, in: vault) { return credential }
        }
        return nil
    }

    func httpAuthenticationCredential(
        for protectionSpace: BrowserHTTPAuthenticationProtectionSpace,
        in spaceID: UUID
    ) async throws -> BrowserCredential? {
        _ = try requireSpace(spaceID)
        guard try credentialAccess(.fill, in: spaceID, origin: protectionSpace.origin).refusal == nil else {
            return nil
        }
        let descriptors = try await groupDescriptors(of: spaceID) {
            try await credentialVault.descriptors(matching: protectionSpace, in: $0)
        }
        // Without a recency answer from the core, nothing is filled.
        guard let descriptor = try? core.mostRecentCredential(descriptors) else {
            return nil
        }
        return try await credentialVault.credential(id: descriptor.id, in: descriptor.spaceID)
    }

    // MARK: - Actions - Groups

    private func requireSpace(_ spaceID: UUID) throws -> SpaceModel {
        guard let space = spaceModel(spaceID) else { throw CredentialVaultError.missingSpace }
        return space
    }

    /// What `read` answers for each vault of the group of `spaceID`, the
    /// primary's first.
    /// Whether the passwords of `spaceID` serve `use`, for a page of `origin`
    /// when one is named, and the Spaces whose vaults hold them, as the core
    /// answers. Throws `missingSpace` for a Space the core does not know.
    func credentialAccess(
        _ use: CredentialUse, in spaceID: UUID, origin: CredentialOrigin? = nil
    ) throws(CredentialVaultError) -> CredentialAccessAnswer {
        do {
            return try core.query(
                CredentialAccess(workspaceID: family.workspaceID, spaceID: spaceID, use: use, origin: origin))
        } catch {
            throw .missingSpace
        }
    }

    private func groupDescriptors(
        of spaceID: UUID, _ read: (UUID) async throws -> [CredentialDescriptor]
    ) async throws -> [CredentialDescriptor] {
        var descriptors: [CredentialDescriptor] = []
        for vault in credentialSpaceIDs(of: spaceID) { descriptors += try await read(vault) }
        return descriptors
    }

    /// The vault of the group of `spaceID` that keeps `existing`, or the one
    /// that keeps the group's new passwords. Throws when `existing` belongs to
    /// another group.
    private func credentialVaultID(of spaceID: UUID, keeping existing: CredentialDescriptor?) throws -> UUID {
        let vaults = credentialSpaceIDs(of: spaceID)
        guard let existing else { return vaults[0] }
        guard vaults.contains(existing.spaceID) else {
            throw CredentialVaultError.spaceMismatch(expected: vaults[0], actual: existing.spaceID)
        }
        return existing.spaceID
    }
}

// MARK: - Preferences

extension BrowserStore {
    /// Stops the Space offering to save passwords for `site`. Saving one on
    /// purpose, and filling, still work there.
    func neverSaveCredentials(for site: CredentialOrigin, in spaceID: UUID) {
        guard var preferences = spaceModel(spaceID)?.settings.credentialPreferences,
            !preferences.neverSavedSites.contains(site)
        else { return }
        preferences.neverSavedSites.append(site)
        updateCredentialPreferences(preferences, in: spaceID)
    }

    /// Lets the Space offer to save passwords for `site` again.
    func allowSavingCredentials(for site: CredentialOrigin, in spaceID: UUID) {
        guard var preferences = spaceModel(spaceID)?.settings.credentialPreferences,
            preferences.neverSavedSites.contains(site)
        else { return }
        preferences.neverSavedSites.removeAll { $0 == site }
        updateCredentialPreferences(preferences, in: spaceID)
    }

    /// Whether the Space offers to save a password a page at `origin` sent:
    /// not in a private window, with its manager off, on a page without
    /// HTTPS, or on a site the person asked never to save for.
    func offersToSaveCredentials(for origin: CredentialOrigin, in spaceID: UUID) -> Bool {
        (try? credentialAccess(.offerSave, in: spaceID, origin: origin))?.refusal == nil
    }

    func updateCredentialPreferences(
        _ preferences: CredentialPreferences,
        in spaceID: UUID
    ) {
        sendSpaceSettings(
            SetCredentialPreferences(
                workspaceID: profileSettingsBrowser.family.workspaceID, spaceID: spaceID, preferences: preferences))
    }

}

// MARK: - Saving

extension BrowserStore {
    /// The core matches the account and plans the save from descriptors
    /// alone. The stored password is compared here and only the answer is
    /// passed on. A core that cannot answer fails the plan: nothing is saved.
    func credentialSavePlan(
        for candidate: BrowserCredentialSaveCandidate,
        in spaceID: UUID,
        now: Date = .now
    ) async throws -> BrowserCredentialSavePlan {
        try validateCredentialSaveCandidate(candidate, in: spaceID, now: now)
        let descriptors = try await groupDescriptors(of: spaceID) {
            try await credentialVault.descriptors(matching: candidate.origin, in: $0)
        }
        try validateCredentialSaveCandidate(candidate, in: spaceID, now: now)
        // A password change found its saved login by the current password,
        // and updates that one even when others share its username.
        let descriptor: CredentialDescriptor?
        if let accountID = candidate.accountID {
            guard let account = descriptors.first(where: { $0.id == accountID }) else {
                throw CredentialVaultError.saveDecisionUnavailable
            }
            descriptor = account
        } else if candidate.username.isEmpty {
            // A password made before the form names its account matches none.
            descriptor = nil
        } else {
            do {
                descriptor = try core.credentialSaveMatch(username: candidate.username, in: descriptors)
            } catch {
                throw CredentialVaultError.saveDecisionUnavailable
            }
        }
        var storedPasswordMatches: Bool?
        if let descriptor {
            let credential = try await credentialVault.credential(
                id: descriptor.id,
                in: descriptor.spaceID
            )
            try validateCredentialSaveCandidate(candidate, in: spaceID, now: now)
            storedPasswordMatches = credential.map { $0.password == candidate.password }
        }
        let stored = descriptor.flatMap { descriptor in
            storedPasswordMatches.map {
                CredentialStoredComparison(id: descriptor.id, passwordMatches: $0)
            }
        }
        guard let plan = try? core.query(CredentialSave(matchID: descriptor?.id, stored: stored)),
            plan.kind == .create || descriptor != nil && plan.id == descriptor?.id
        else { throw CredentialVaultError.saveDecisionUnavailable }
        return BrowserCredentialSavePlan(kind: plan.kind, existing: plan.kind == .create ? nil : descriptor)
    }

    /// The saved login, among those the Space keeps for the candidate's site,
    /// whose password is the candidate's current password: the most recent
    /// when several are. Nil when none is, or the candidate has no current
    /// password. The passwords are compared here; the core only chooses among
    /// the logins that match.
    func accountHoldingCurrentPassword(
        of candidate: BrowserCredentialSaveCandidate,
        in spaceID: UUID
    ) async throws -> CredentialDescriptor? {
        guard let currentPassword = candidate.currentPassword else { return nil }
        let descriptors = try await groupDescriptors(of: spaceID) {
            try await credentialVault.descriptors(matching: candidate.origin, in: $0)
        }
        var holding: [CredentialDescriptor] = []
        for descriptor in descriptors {
            let credential = try await credentialVault.credential(id: descriptor.id, in: descriptor.spaceID)
            if credential?.password == currentPassword { holding.append(descriptor) }
        }
        return try core.mostRecentCredential(holding)
    }

    /// Saves `candidate` as the core plans it. Saves take turns, so one for an
    /// account that another is still adding updates it.
    func commitCredentialSave(
        _ candidate: BrowserCredentialSaveCandidate,
        in spaceID: UUID,
        now: Date = .now
    ) async throws {
        try validateCredentialSaveCandidate(candidate, in: spaceID, now: now)
        guard let url = URL(string: candidate.origin.description) else {
            throw CredentialVaultError.invalidOrigin
        }
        let preceding = credentialSave
        let save = Task { @MainActor [self] in
            _ = await preceding?.result
            let plan = try await credentialSavePlan(for: candidate, in: spaceID, now: now)
            guard plan.kind != .alreadyStored else { return }
            try await saveCredential(
                username: candidate.username, password: candidate.password, for: url, in: spaceID,
                replacing: plan.existing, now: now)
        }
        credentialSave = save
        try await save.value
    }

    @discardableResult
    func saveCredential(
        username: String,
        password: String,
        for url: URL,
        in spaceID: UUID,
        displayName: String? = nil,
        replacing existing: CredentialDescriptor? = nil,
        isSynchronizable: Bool? = nil,
        now: Date = Date()
    ) async throws -> CredentialDescriptor {
        let space = try requireSpace(spaceID)
        let origin = CredentialOrigin(url: url)
        if let refusal = try credentialAccess(.save, in: spaceID, origin: origin).refusal {
            throw CredentialVaultError(refusal)
        }
        let resolvedSynchronization =
            isSynchronizable
            ?? space.settings.credentialPreferences.syncsOhmPasswordsWithICloud
        guard let origin else {
            throw CredentialVaultError.invalidOrigin
        }

        // A group keeps new passwords in its primary, and each one where it is.
        let vaultID = try credentialVaultID(of: spaceID, keeping: existing)
        let descriptor: CredentialDescriptor
        if var existing {
            guard existing.origins.contains(origin) else {
                throw CredentialVaultError.invalidOrigin
            }
            existing.username = username
            existing.displayName = displayName?.nilIfEmpty ?? existing.displayName
            existing.updatedAt = now
            existing.passwordChangedAt = now
            existing.isSynchronizable = resolvedSynchronization
            descriptor = existing
        } else {
            descriptor = CredentialDescriptor(
                spaceID: vaultID,
                origin: origin,
                username: username,
                displayName: displayName?.nilIfEmpty,
                createdAt: now,
                isSynchronizable: resolvedSynchronization
            )
        }
        try await credentialVault.save(
            BrowserCredential(descriptor: descriptor, password: password),
            in: vaultID
        )
        return descriptor
    }

    /// Throws why the Space takes no passwords from another app: a private
    /// window, or its password manager being off.
    func requireImportAccess(in spaceID: UUID) throws {
        if let refusal = try credentialAccess(.save, in: spaceID).refusal { throw CredentialVaultError(refusal) }
    }

    /// Saves a new login another app handed over, with its notes and code, in
    /// the vault that keeps the group's new passwords and under the Space's
    /// iCloud choice.
    func importCredential(
        _ credential: BrowserCredential, extras: BrowserCredentialExtras, in spaceID: UUID
    ) async throws {
        let space = try requireSpace(spaceID)
        try requireImportAccess(in: spaceID)
        let vaultID = try credentialVaultID(of: spaceID, keeping: nil)
        var imported = credential.moved(to: vaultID)
        imported.descriptor.isSynchronizable = space.settings.credentialPreferences.syncsOhmPasswordsWithICloud
        try await credentialVault.save(imported, in: vaultID)
        guard !extras.isEmpty else { return }
        try await credentialVault.saveExtras(extras, for: imported.descriptor, in: vaultID)
    }

    @discardableResult
    func saveHTTPAuthenticationCredential(
        username: String,
        password: String,
        protectionSpace: BrowserHTTPAuthenticationProtectionSpace,
        in spaceID: UUID,
        replacing existing: CredentialDescriptor? = nil,
        now: Date = Date()
    ) async throws -> CredentialDescriptor {
        let space = try requireSpace(spaceID)
        if let refusal = try credentialAccess(.save, in: spaceID, origin: protectionSpace.origin).refusal {
            throw CredentialVaultError(refusal)
        }

        let vaultID = try credentialVaultID(of: spaceID, keeping: existing)
        let descriptor: CredentialDescriptor
        if var existing {
            guard existing.origin == protectionSpace.origin,
                existing.scope == protectionSpace.credentialScope
            else {
                throw CredentialVaultError.invalidOrigin
            }
            existing.username = username
            existing.updatedAt = now
            existing.lastUsedAt = now
            existing.isSynchronizable =
                space.settings.credentialPreferences.syncsOhmPasswordsWithICloud
            descriptor = existing
        } else {
            descriptor = CredentialDescriptor(
                spaceID: vaultID,
                origin: protectionSpace.origin,
                scope: protectionSpace.credentialScope,
                username: username,
                createdAt: now,
                lastUsedAt: now,
                isSynchronizable:
                    space.settings.credentialPreferences.syncsOhmPasswordsWithICloud
            )
        }
        try await credentialVault.save(
            BrowserCredential(descriptor: descriptor, password: password),
            in: vaultID
        )
        return descriptor
    }

    /// Keeps `signIn` as a login of its own, never in a password's entry, or
    /// notes that the one the site has was used again. A provider that didn't
    /// say who signed in adds nothing to a site that has several accounts.
    func rememberProviderSignIn(_ signIn: ProviderSignIn, in spaceID: UUID, now: Date = .now) async throws {
        let space = try requireSpace(spaceID)
        if let refusal = try credentialAccess(.offerSave, in: spaceID, origin: signIn.site).refusal {
            throw CredentialVaultError(refusal)
        }
        let kept = try await providerSignIns(for: signIn.site, in: spaceID)
            .filter { $0.scope.provider?.name == signIn.provider }
        let known = kept.first {
            signIn.account.isEmpty || $0.username.isEmpty
                || $0.username.caseInsensitiveCompare(signIn.account) == .orderedSame
        }
        if signIn.account.isEmpty, kept.count > 1 { return }
        var login =
            try known
            ?? CredentialDescriptor(
                spaceID: credentialVaultID(of: spaceID, keeping: nil), origin: signIn.site, username: "",
                createdAt: now, isSynchronizable: space.settings.credentialPreferences.syncsOhmPasswordsWithICloud)
        // A site that sent the person by itself says nothing of the button they pressed before.
        let way = signIn.page == nil ? login.scope.provider : nil
        login.scope = .provider(
            way ?? CredentialProvider(name: signIn.provider, page: signIn.page, control: signIn.control))
        login.username = signIn.account.nilIfEmpty ?? login.username
        login.sites = Array(
            (login.sites + signIn.otherSites.filter { !login.origins.contains($0) })
                .prefix(CredentialDescriptor.maximumSites))
        login.lastUsedAt = now
        try await credentialVault.save(BrowserCredential(descriptor: login, password: ""), in: login.spaceID)
    }

    /// Notes that `credential` just signed in, so what was used last comes first.
    func noteUse(of credential: BrowserCredential, now: Date = .now) async throws {
        var used = credential
        used.descriptor.lastUsedAt = now
        try await credentialVault.save(used, in: used.descriptor.spaceID)
    }

    /// Deletes the password `id` names from whichever vault of the Space's
    /// group keeps it.
    func deleteCredential(id: UUID, in spaceID: UUID) async throws {
        _ = try requireSpace(spaceID)
        for vault in credentialSpaceIDs(of: spaceID) {
            guard try await credentialVault.descriptors(in: vault).contains(where: { $0.id == id }) else { continue }
            try await credentialVault.delete(id: id, in: vault)
        }
    }

    /// Saves what the person changed about the login `id` in Settings: its
    /// title, username, sites, and, where given, its password and the notes
    /// and code it keeps beside it. A password that changed is stamped with
    /// when it did. Returns the login as saved.
    @discardableResult
    func editCredential(
        id: UUID,
        in spaceID: UUID,
        edit: BrowserCredentialEdit,
        now: Date = Date()
    ) async throws -> CredentialDescriptor {
        _ = try requireSpace(spaceID)
        guard let saved = try await credential(id: id, in: spaceID) else {
            throw CredentialVaultError.missingCredential
        }
        var descriptor = saved.descriptor
        let vaultID = descriptor.spaceID
        descriptor.displayName = edit.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        descriptor.username = edit.username.trimmingCharacters(in: .whitespacesAndNewlines)
        var sites: [CredentialOrigin] = []
        for site in edit.sites where site != descriptor.origin && !sites.contains(site) {
            sites.append(site)
        }
        descriptor.sites = Array(sites.prefix(CredentialDescriptor.maximumSites))
        let password = edit.password ?? saved.password
        if password != saved.password { descriptor.passwordChangedAt = now }
        descriptor.updatedAt = now
        try await credentialVault.save(BrowserCredential(descriptor: descriptor, password: password), in: vaultID)
        if let extras = edit.extras {
            try await credentialVault.saveExtras(extras, for: descriptor, in: vaultID)
        }
        return descriptor
    }

    private func validateCredentialSaveCandidate(
        _ candidate: BrowserCredentialSaveCandidate,
        in spaceID: UUID,
        now: Date
    ) throws {
        _ = try requireSpace(spaceID)
        if let refusal = try credentialAccess(.save, in: spaceID).refusal {
            throw CredentialVaultError(refusal)
        }
        let check = CredentialSaveCheck(
            origin: candidate.origin, topLevelOrigin: candidate.topLevelOrigin,
            submittedAt: candidate.submittedAt.timeIntervalSince1970, now: now.timeIntervalSince1970)
        switch (try? core.query(check))?.validity {
        case .accepted: return
        case .insecureOrigin: throw CredentialVaultError.insecureOrigin
        case .stale: throw CredentialVaultError.staleSaveCandidate
        case nil: throw CredentialVaultError.saveDecisionUnavailable
        }
    }
}
