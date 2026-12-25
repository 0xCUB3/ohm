import Foundation

// MARK: - Suggestion Loading

extension BrowserStore {
    func credentialSuggestions(for origin: CredentialOrigin, in spaceID: UUID) async throws -> [CredentialDescriptor] {
        guard let url = URL(string: origin.description) else { throw CredentialVaultError.invalidOrigin }
        return try await credentialSuggestions(for: url, in: spaceID)
    }
}

// MARK: - Lookup

extension BrowserStore {
    /// Selected Space when unlocked, otherwise the first unlocked Space (or first Space).
    var credentialHome: UUID? {
        let spaces = [spaceModel(selectedSpaceID)].compactMap { $0 } + spaceModels
        return (spaces.first { !$0.requiresAuthentication } ?? spaces.first)?.id
    }

    func credentialSuggestions(for url: URL, in spaceID: UUID) async throws -> [CredentialDescriptor] {
        let origin = CredentialOrigin(url: url)
        guard try allowsFill(in: spaceID, origin: origin) else { return [] }
        guard let origin else { throw CredentialVaultError.invalidOrigin }
        return try await credentialVault.descriptors(matching: origin)
    }

    /// Federated sign-in accounts for `origin` under the same fill access rules as passwords.
    func providerSignIns(for origin: CredentialOrigin, in spaceID: UUID) async throws -> [CredentialDescriptor] {
        guard try allowsFill(in: spaceID, origin: origin) else { return [] }
        return try await credentialVault.providerSignIns(matching: origin)
    }

    func httpAuthenticationCredential(
        for protectionSpace: BrowserHTTPAuthenticationProtectionSpace, in spaceID: UUID
    ) async throws -> BrowserCredential? {
        guard try allowsFill(in: spaceID, origin: protectionSpace.origin) else { return nil }
        let descriptors = try await credentialVault.descriptors(matching: protectionSpace)
        guard let descriptor = try? core.mostRecentCredential(descriptors) else { return nil }
        return try await credentialVault.credential(id: descriptor.id)
    }

    // MARK: - Actions - Access

    private func allowsFill(in spaceID: UUID, origin: CredentialOrigin?) throws -> Bool {
        _ = try requireSpace(spaceID)
        return try credentialAccess(.fill, in: spaceID, origin: origin).refusal == nil
    }

    private func requireSpace(_ spaceID: UUID) throws -> SpaceModel {
        guard let space = spaceModel(spaceID) else { throw CredentialVaultError.missingSpace }
        return space
    }

    private func requireCredentialAccess(_ use: CredentialUse, in spaceID: UUID, origin: CredentialOrigin? = nil)
        throws
    {
        _ = try requireSpace(spaceID)
        if let refusal = try credentialAccess(use, in: spaceID, origin: origin).refusal {
            throw CredentialVaultError(refusal)
        }
    }

    /// Queries the core for whether `spaceID` allows `use` (optionally scoped to `origin`).
    func credentialAccess(
        _ use: CredentialUse, in spaceID: UUID, origin: CredentialOrigin? = nil
    ) throws(CredentialVaultError) -> CredentialAccessAnswer {
        do {
            return try core.query(
                CredentialAccess(workspaceID: family.workspaceID, spaceID: spaceID, use: use, origin: origin))
        } catch { throw .missingSpace }
    }
}

// MARK: - Preferences

extension BrowserStore {
    /// Sites excluded from save prompts across all Spaces.
    var excludedPasswordSites: [CredentialOrigin] {
        Set(spaceModels.flatMap(\.settings.credentialPreferences.neverSavedSites)).sorted { $0.host < $1.host }
    }

    /// Excludes `site` from save prompts in `spaceID` without affecting manual saves or filling.
    func neverSaveCredentials(for site: CredentialOrigin, in spaceID: UUID) {
        guard var preferences = spaceModel(spaceID)?.settings.credentialPreferences,
            !preferences.neverSavedSites.contains(site)
        else { return }
        preferences.neverSavedSites.append(site)
        updateCredentialPreferences(preferences, in: spaceID)
    }

    /// Re-enables save prompts for `site` in every Space that excluded it.
    func allowSavingCredentials(for site: CredentialOrigin) {
        for space in spaceModels where space.settings.credentialPreferences.neverSavedSites.contains(site) {
            var preferences = space.settings.credentialPreferences
            preferences.neverSavedSites.removeAll { $0 == site }
            updateCredentialPreferences(preferences, in: space.id)
        }
    }

    func offersToSaveCredentials(for origin: CredentialOrigin, in spaceID: UUID) -> Bool {
        (try? credentialAccess(.offerSave, in: spaceID, origin: origin))?.refusal == nil
    }

    func updateCredentialPreferences(_ preferences: CredentialPreferences, in spaceID: UUID) {
        let workspace = profileSettingsBrowser.family.workspaceID
        sendSpaceSettings(SetCredentialPreferences(workspaceID: workspace, spaceID: spaceID, preferences: preferences))
    }
}

// MARK: - Saving

extension BrowserStore {
    /// Plans a save using the core; only password-equality booleans leave this layer.
    func credentialSavePlan(
        for candidate: BrowserCredentialSaveCandidate, in spaceID: UUID, now: Date = .now
    ) async throws -> BrowserCredentialSavePlan {
        try validateCredentialSaveCandidate(candidate, in: spaceID, now: now)
        let descriptors = try await credentialVault.descriptors(matching: candidate.origin)
        try validateCredentialSaveCandidate(candidate, in: spaceID, now: now)
        let descriptor: CredentialDescriptor?
        if let accountID = candidate.accountID {
            guard let account = descriptors.first(where: { $0.id == accountID }) else {
                throw CredentialVaultError.saveDecisionUnavailable
            }
            descriptor = account
        } else if candidate.username.isEmpty {
            descriptor = nil
        } else {
            do {
                descriptor = try core.credentialSaveMatch(username: candidate.username, in: descriptors)
            } catch {
                throw CredentialVaultError.saveDecisionUnavailable
            }
        }
        var stored: CredentialStoredComparison?
        if let descriptor {
            let credential = try await credentialVault.credential(id: descriptor.id)
            try validateCredentialSaveCandidate(candidate, in: spaceID, now: now)
            stored = credential.map {
                CredentialStoredComparison(id: descriptor.id, passwordMatches: $0.password == candidate.password)
            }
        }
        guard let plan = try? core.query(CredentialSave(matchID: descriptor?.id, stored: stored)),
            plan.kind == .create || (descriptor != nil && plan.id == descriptor?.id)
        else { throw CredentialVaultError.saveDecisionUnavailable }
        return BrowserCredentialSavePlan(kind: plan.kind, existing: plan.kind == .create ? nil : descriptor)
    }

    /// Most recent saved login for `candidate.origin` matching `candidate.currentPassword`, if any.
    func accountHoldingCurrentPassword(
        of candidate: BrowserCredentialSaveCandidate, in spaceID: UUID
    ) async throws -> CredentialDescriptor? {
        guard let currentPassword = candidate.currentPassword else { return nil }
        var holding: [CredentialDescriptor] = []
        for descriptor in try await credentialVault.descriptors(matching: candidate.origin) {
            if try await credentialVault.credential(id: descriptor.id)?.password == currentPassword {
                holding.append(descriptor)
            }
        }
        return try core.mostRecentCredential(holding)
    }

    /// Serializes credential saves so back-to-back submissions for the same account update in order.
    func commitCredentialSave(
        _ candidate: BrowserCredentialSaveCandidate, in spaceID: UUID, now: Date = .now
    ) async throws {
        try validateCredentialSaveCandidate(candidate, in: spaceID, now: now)
        guard let url = URL(string: candidate.origin.description) else { throw CredentialVaultError.invalidOrigin }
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
        username: String, password: String, for url: URL, in spaceID: UUID,
        displayName: String? = nil, replacing existing: CredentialDescriptor? = nil, now: Date = Date()
    ) async throws -> CredentialDescriptor {
        let origin = CredentialOrigin(url: url)
        try requireCredentialAccess(.save, in: spaceID, origin: origin)
        guard let origin else { throw CredentialVaultError.invalidOrigin }
        let descriptor: CredentialDescriptor
        if let existing {
            var updated = existing
            guard updated.origins.contains(origin) else { throw CredentialVaultError.invalidOrigin }
            (updated.username, updated.displayName) = (username, displayName?.nilIfEmpty ?? updated.displayName)
            (updated.updatedAt, updated.passwordChangedAt) = (now, now)
            descriptor = updated
        } else {
            descriptor = CredentialDescriptor(
                spaceID: spaceID, origin: origin, username: username,
                displayName: displayName?.nilIfEmpty, createdAt: now)
        }
        try await credentialVault.save(BrowserCredential(descriptor: descriptor, password: password))
        return descriptor
    }

    func requireImportAccess(in spaceID: UUID) throws {
        if let refusal = try credentialAccess(.save, in: spaceID).refusal { throw CredentialVaultError(refusal) }
    }

    func importCredential(
        _ credential: BrowserCredential, extras: BrowserCredentialExtras, in spaceID: UUID
    ) async throws {
        try requireImportAccess(in: spaceID)
        try await credentialVault.save(credential)
        guard !extras.isEmpty else { return }
        try await credentialVault.saveExtras(extras, for: credential.descriptor)
    }

    @discardableResult
    func saveHTTPAuthenticationCredential(
        username: String, password: String, protectionSpace: BrowserHTTPAuthenticationProtectionSpace,
        in spaceID: UUID, replacing existing: CredentialDescriptor? = nil, now: Date = Date()
    ) async throws -> CredentialDescriptor {
        try requireCredentialAccess(.save, in: spaceID, origin: protectionSpace.origin)
        let descriptor: CredentialDescriptor
        if var existing {
            guard existing.origin == protectionSpace.origin, existing.scope == protectionSpace.credentialScope else {
                throw CredentialVaultError.invalidOrigin
            }
            (existing.username, existing.updatedAt, existing.lastUsedAt) = (username, now, now)
            descriptor = existing
        } else {
            descriptor = CredentialDescriptor(
                spaceID: spaceID, origin: protectionSpace.origin, scope: protectionSpace.credentialScope,
                username: username, createdAt: now, lastUsedAt: now)
        }
        try await credentialVault.save(BrowserCredential(descriptor: descriptor, password: password))
        return descriptor
    }

    /// Stores a federated sign-in separately from password entries, ignoring anonymous repeats on multi-account sites.
    func rememberProviderSignIn(_ signIn: ProviderSignIn, in spaceID: UUID, now: Date = .now) async throws {
        try requireCredentialAccess(.offerSave, in: spaceID, origin: signIn.site)
        let kept = try await providerSignIns(for: signIn.site, in: spaceID)
            .filter { $0.scope.provider?.name == signIn.provider }
        let known = kept.first {
            signIn.account.isEmpty || $0.username.isEmpty
                || $0.username.caseInsensitiveCompare(signIn.account) == .orderedSame
        }
        if signIn.account.isEmpty, kept.count > 1 { return }
        var login = known ?? CredentialDescriptor(spaceID: spaceID, origin: signIn.site, username: "", createdAt: now)
        // Preserve the prior page/control when the site initiated the redirect itself.
        let way = signIn.page == nil ? login.scope.provider : nil
        login.scope = .provider(
            way ?? CredentialProvider(name: signIn.provider, page: signIn.page, control: signIn.control))
        login.username = signIn.account.nilIfEmpty ?? login.username
        let extraSites = signIn.otherSites.filter { !login.origins.contains($0) }
        login.sites = Array((login.sites + extraSites).prefix(CredentialDescriptor.maximumSites))
        login.lastUsedAt = now
        try await credentialVault.save(BrowserCredential(descriptor: login, password: ""))
    }

    func noteUse(of credential: BrowserCredential, now: Date = .now) async throws {
        try await credentialVault.noteUse(of: credential.descriptor.id, at: now)
    }

    /// Updates a saved login's metadata, optional password, and extras; stamps `passwordChangedAt` on password change.
    @discardableResult
    func editCredential(id: UUID, edit: BrowserCredentialEdit, now: Date = Date()) async throws
        -> CredentialDescriptor
    {
        guard let saved = try await credentialVault.credential(id: id) else {
            throw CredentialVaultError.missingCredential
        }
        var descriptor = saved.descriptor
        descriptor.displayName = edit.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        descriptor.username = edit.username.trimmingCharacters(in: .whitespacesAndNewlines)
        var sites: [CredentialOrigin] = []
        for site in edit.sites where site != descriptor.origin && !sites.contains(site) { sites.append(site) }
        descriptor.sites = Array(sites.prefix(CredentialDescriptor.maximumSites))
        let password = edit.password ?? saved.password
        if password != saved.password { descriptor.passwordChangedAt = now }
        descriptor.updatedAt = now
        try await credentialVault.save(BrowserCredential(descriptor: descriptor, password: password))
        if let extras = edit.extras { try await credentialVault.saveExtras(extras, for: descriptor) }
        return descriptor
    }

    private func validateCredentialSaveCandidate(
        _ candidate: BrowserCredentialSaveCandidate, in spaceID: UUID, now: Date
    ) throws {
        try requireCredentialAccess(.save, in: spaceID)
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
