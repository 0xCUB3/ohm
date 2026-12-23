import Foundation

// MARK: - Spaces and Import

extension BrowserStore {
    func attachAgentVault(_ controller: OhmAgentVaultController) {
        agentVault = controller
    }

    /// Adds a Space in a house's look, which the core gives it, and shows it in
    /// this window unless `shows` is false. With `partnerID` it is a Sub-Space
    /// right after that Space and shares its session, but not its pinned tabs,
    /// unless they are a group that shares them already. Throws the rule that
    /// refused it, such as the Space limit.
    func addSpace(_ id: UUID = UUID(), sharingWith partnerID: UUID? = nil, shows: Bool = true) throws(Rejection) {
        let (workspaceID, windowID) = (family.workspaceID, shows ? self.windowID : UUID())
        guard let partnerID else {
            try family.commit(
                CreateSpace(workspaceID: workspaceID, windowID: windowID, spaceID: id), from: self)
            return
        }
        let primary = spaceModel(partnerID).map(primary)
        let startsGroup = spaceModels.count { self.primary(of: $0) === primary } == 1
        try family.commit(
            AddSubSpace(workspaceID: workspaceID, windowID: windowID, spaceID: id, fromSpaceID: partnerID), from: self)
        guard startsGroup else { return }
        try family.commit(
            SetSeparatePinnedTabs(workspaceID: workspaceID, spaceID: id, separates: true), from: self)
    }

    /// Sets what every chat in a Space is told; blank text clears it.
    func setInstructions(_ text: String, in spaceID: UUID) throws(Rejection) {
        let owner = profileSettingsBrowser
        try owner.family.commit(
            SetSpaceInstructions(workspaceID: owner.family.workspaceID, spaceID: spaceID, instructions: text),
            from: owner)
    }

    /// Deletes a Space in two steps the core saves before each returns: the
    /// deletion begins, the platform erases the data of the profiles it
    /// erases and the Space's passwords, then the Space goes. A primary that
    /// leads Sub-Spaces hands its group to `newPrimaryID`, one of them, or to
    /// the first, which takes the group's passwords; any other Space's go to
    /// one that stays. A relaunch resumes a deletion that began, with the operation it
    /// recorded. Throws the rule the core applied or why erasing failed; the
    /// Space is then kept.
    func deleteSpace(
        _ id: UUID,
        newPrimaryID: UUID? = nil,
        dataDeleter: any BrowserSpaceDataDeleting
    ) async throws {
        guard spaceModel(id) != nil else {
            throw BrowserSpaceDeletionError.missingSpace
        }
        guard family.beginDeletingSpace(id) else {
            throw BrowserSpaceDeletionError.alreadyDeleting
        }
        defer { family.finishDeletingSpace(id) }

        let operationID = workspaceModel?.spaceDeletions.first(where: { $0.spaceID == id })?.id ?? UUID()
        try family.commit(
            BeginDeletingSpace(
                workspaceID: family.workspaceID, windowID: windowID, spaceID: id,
                operationID: operationID, newPrimaryID: newPrimaryID),
            from: self)
        guard let deletion = workspaceModel?.spaceDeletions.first(where: { $0.spaceID == id }) else {
            throw BrowserSpaceDeletionError.missingSpace
        }

        // Passwords and passkeys outlive their Space, whoever deleted it. Only those behind a lock go with it.
        let heirID = deletion.successorID ?? heir(of: id)
        family.spaceWent?(id, heirID)
        if let heirID {
            try await credentialVault.copyAll(from: id, to: heirID)
            let kept = Set(try await credentialVault.descriptors(in: heirID).map(\.id))
            let logins = try await credentialVault.descriptors(in: id).map(\.id)
            guard logins.allSatisfy(kept.contains) else { throw CredentialVaultError.missingCredential }
            try await agentVault?.copySpaceVault(from: id, to: heirID, loginCredentialIDs: logins)
        }
        try await dataDeleter.deleteData(for: deletion)
        try await credentialVault.deleteAll(in: id)
        try await agentVault?.deleteSpaceVault(in: id)

        try family.commit(
            FinishDeletingSpace(
                workspaceID: family.workspaceID, windowID: windowID, spaceID: id,
                operationID: operationID),
            from: self)
        // Only where the folder is goes, never the folder.
        BrowserSpaceFolders.shared[id] = nil
    }

    /// The Space that takes the passwords of the Space `id`, which goes: the default one, or the first that stays.
    private func heir(of id: UUID) -> UUID? {
        guard spaceModel(id)?.settings.requiresAuthentication == false else { return nil }
        let leaving = Set((workspaceModel?.spaceDeletions ?? []).map(\.spaceID))
        let staying = spaceModels.map(\.id).filter { $0 != id && !leaving.contains($0) }
        return staying.first { $0 == workspaceModel?.defaultSpaceID } ?? staying.first
    }

    func resumePendingSpaceDeletions(dataDeleter: any BrowserSpaceDataDeleting) async {
        var attempted: Set<UUID> = []
        while let intent = (workspaceModel?.spaceDeletions ?? []).first(where: {
            !attempted.contains($0.spaceID) && !family.isActivelyDeletingSpace($0.spaceID)
        }) {
            attempted.insert(intent.spaceID)
            do { try await deleteSpace(intent.spaceID, dataDeleter: dataDeleter) } catch {
                localSyncErrorDescription = String(
                    localized: "Space cleanup needs another attempt: \(error.localizedDescription)")
            }
        }
    }

    @discardableResult
    func updateSpaceIdentity(
        _ spaceID: UUID,
        name: String,
        symbol: String,
        accent: SpaceAccent
    ) -> Rejection? {
        let owner = profileSettingsBrowser
        do throws(Rejection) {
            try owner.family.commit(
                SetSpaceIdentity(
                    workspaceID: owner.family.workspaceID, spaceID: spaceID, name: name,
                    symbol: symbol, accent: accent),
                from: owner)
            return nil
        } catch {
            return error
        }
    }

    func setDefaultSpace(_ spaceID: UUID) {
        sendSpaceSettings(
            SetDefaultSpace(workspaceID: profileSettingsBrowser.family.workspaceID, spaceID: spaceID))
    }

    /// Sets whether a Space asks for the device's owner before it shows, and
    /// locks it at once when it does. Answers the rule that refused it, such as
    /// taking the lock off a Space that is locked.
    @discardableResult
    func setSpaceLock(_ asks: Bool, in spaceID: UUID) -> Rejection? {
        let owner = profileSettingsBrowser
        do throws(Rejection) {
            try owner.family.commit(
                SetSpaceAccess(
                    workspaceID: owner.family.workspaceID, spaceID: spaceID,
                    policy: asks ? .deviceOwnerAuthentication : .open),
                from: owner)
            if asks { try core.send(LockSpace(spaceID: spaceID)) }
            return nil
        } catch {
            return error
        }
    }

    /// Sends an intent about a Space's settings to the workspace that owns
    /// the Space's profile: this one, or the one a borrowed workspace borrows
    /// its Space from. Answers whether the session changed.
    @discardableResult
    func sendSpaceSettings(_ intent: some Intent) -> Bool {
        let owner = profileSettingsBrowser
        return owner.family.send(intent, from: owner)
    }

    /// The choices the core offers for `item` of `space`'s settings on `tab`,
    /// or none where it isn't a menu.
    func settingsOptions(of item: SettingsItem, on tab: SettingsSpaceTab, in space: SpaceModel) -> [SettingsOption] {
        let page = try? core.query(
            SettingsSpaceTabContent(tab: tab, workspaceID: family.workspaceID, spaceID: space.id, systemFeatures: []))
        let row = page?.sections.lazy.flatMap(\.rows).first { $0.item == item }
        guard case .settingsMenuControl(let menu) = row?.control else { return [] }
        return menu.options
    }

    /// Sets a Space's browsing preferences through the core: when it cleans up
    /// current tabs, how it blocks content and how long it keeps what it
    /// browses, only when they differ from what the read model holds. What the
    /// Space searches with is `setSearch`'s.
    func updateBrowsingPreferences(
        _ preferences: BrowsingPreferences,
        in spaceID: UUID
    ) {
        let owner = profileSettingsBrowser
        guard let current = owner.spaceModel(spaceID)?.settings.browsingPreferences else { return }
        guard
            preferences.currentTabCleanup != current.currentTabCleanup
                || preferences.contentBlocking != current.contentBlocking
                || preferences.dataRetention != current.dataRetention
        else { return }
        sendSpaceSettings(
            SetBrowsingPreferences(
                workspaceID: owner.family.workspaceID, spaceID: spaceID,
                currentTabCleanup: preferences.currentTabCleanup,
                contentBlocking: preferences.contentBlocking, dataRetention: preferences.dataRetention))
    }
}

// MARK: - Folders

extension BrowserStore {
    @discardableResult
    func addFolder(
        title: String = BrowserStore.newFolderTitle,
        color: BrandColor = .folderDefault,
        parentID: UUID? = nil,
        in spaceID: UUID
    ) -> UUID? {
        let folderID = UUID()
        guard
            family.send(
                CreateFolder(
                    workspaceID: family.workspaceID, spaceID: spaceID, folderID: folderID,
                    placement: .saved, parentID: parentID, title: title, color: color,
                    symbol: FolderState.defaultSymbol,
                    tabIDs: [], leavesSplits: false, isGroup: false),
                from: self)
        else { return nil }
        return folderID
    }

    /// Whether a folder may be created inside `parentID`. The core answers
    /// with its folder count and depth limits.
    func canAddFolder(inside parentID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        guard spaceModel(matching: assignment) != nil else { return false }
        return family.canSend(
            CreateFolder(
                workspaceID: family.workspaceID, spaceID: assignment.spaceID, folderID: UUID(),
                placement: .saved, parentID: parentID, title: nil, color: nil, symbol: nil, tabIDs: [],
                leavesSplits: false, isGroup: false),
            from: self)
    }

    @discardableResult
    func addFolder(
        title: String = BrowserStore.newFolderTitle,
        color: BrandColor = .folderDefault,
        parentID: UUID? = nil,
        matching assignment: BrowserSpaceRuntimeAssignment
    ) -> UUID? {
        guard spaceModel(matching: assignment) != nil else { return nil }
        return addFolder(
            title: title,
            color: color,
            parentID: parentID,
            in: assignment.spaceID
        )
    }

    @discardableResult
    func renameFolder(_ folderID: UUID, in spaceID: UUID, title: String) -> Bool {
        guard renameSessionFolder(folderID, in: spaceID, title: title) else { return false }
        return true
    }

    @discardableResult
    func renameFolder(
        _ folderID: UUID,
        matching assignment: BrowserSpaceRuntimeAssignment,
        title: String
    ) -> Bool {
        guard let space = spaceModel(matching: assignment), space.folders.contains(folderID)
        else { return false }
        return renameFolder(folderID, in: assignment.spaceID, title: title)
    }

    @discardableResult
    func setFolderCollapsed(
        _ folderID: UUID,
        in spaceID: UUID,
        isCollapsed: Bool
    ) -> Bool {
        guard
            collapseSessionFolder(
                folderID,
                in: spaceID,
                isCollapsed: isCollapsed
            )
        else { return false }
        return true
    }

    /// Collapses every open folder of the Space, however deep, as the core's
    /// rule says; groups keep their state and every tab stays where it is.
    @discardableResult
    func collapseAllFolders(matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        guard spaceModel(matching: assignment) != nil else { return false }
        return collapseAllSessionFolders(in: assignment.spaceID)
    }

    /// Whether the Space this window shows is unlocked and has a folder open
    /// to collapse, as the core's command rule says.
    func canCollapseShownSpaceFolders(accessController: BrowserSpaceAccessController) -> Bool {
        guard let space = shownSpace, !accessController.isLocked(space) else { return false }
        return allows(.collapseAllFolders)
    }

    /// Collapses every open folder of the Space this window shows, unless it
    /// is locked.
    @discardableResult
    func collapseShownSpaceFolders(accessController: BrowserSpaceAccessController) -> Bool {
        guard let space = shownSpace, !accessController.isLocked(space) else { return false }
        return collapseAllFolders(matching: BrowserSpaceRuntimeAssignment(space: space))
    }

    @discardableResult
    func deleteFolder(_ folderID: UUID, in spaceID: UUID) -> Bool {
        guard deleteSessionFolder(folderID, in: spaceID) else { return false }
        return true
    }

    @discardableResult
    func deleteFolder(
        _ folderID: UUID,
        matching assignment: BrowserSpaceRuntimeAssignment
    ) -> Bool {
        guard let space = spaceModel(matching: assignment), space.folders.contains(folderID)
        else { return false }
        return deleteFolder(folderID, in: assignment.spaceID)
    }

    /// Deletes a folder and everything inside it, its tabs into the archive, and offers this window's Undo for it.
    @discardableResult
    func deleteFolderAndContents(_ folderID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        guard !isDeleting(assignment.spaceID), let space = spaceModel(matching: assignment),
            space.folders.contains(folderID)
        else { return false }
        // Each page of the tabs the core would delete is asked whether it may
        // go before the core deletes them.
        let deleting = FolderDeletionTabs(workspaceID: family.workspaceID, spaceID: space.id, folderID: folderID)
        guard let tabIDs = try? core.query(deleting).tabIDs else { return false }
        let tabs = tabIDs.map {
            BrowserTabRuntimeAssignment(tabID: $0, spaceID: assignment.spaceID, profileID: assignment.profileID)
        }
        return performPageDismissal(of: tabs) { [weak self] in
            // A tab that joined or left the folder while its pages were asked
            // was not asked itself, so the folder stays as it is.
            guard let self, self.spaceModel(matching: assignment) != nil,
                Set((try? self.core.query(deleting).tabIDs) ?? []) == Set(tabIDs)
            else { return false }
            let title = space.folders.model(folderID)?.title ?? ""
            let clearID = UUID()
            guard
                self.family.send(
                    DeleteFolderAndContents(
                        workspaceID: self.family.workspaceID, windowID: self.windowID, spaceID: assignment.spaceID,
                        folderID: folderID, clearID: clearID),
                    from: self)
            else { return false }
            self.clearUndo?.offerUndo(
                of: BrowserTabsClearing(id: clearID, space: assignment, scope: .folder(folderID, title: title)))
            return true
        }
    }
}
