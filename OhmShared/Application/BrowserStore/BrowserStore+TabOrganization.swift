import Foundation

// MARK: - Organization

extension BrowserStore {
    /// Pins a tab in the shown Space, or returns a pinned tab to open tabs.
    @discardableResult
    func togglePin(_ id: UUID) throws(Rejection) -> Bool {
        guard let space = shownSpace else { return false }
        try family.commit(TogglePin(workspaceID: family.workspaceID, spaceID: space.id, tabID: id), from: self)
        return true
    }

    @discardableResult
    func moveTab(
        _ id: UUID, from sourceSpaceID: UUID? = nil, to placement: TabPlacement,
        folderID: UUID? = nil, before destinationTabID: UUID? = nil
    ) -> Bool {
        guard let source = spaceModels.first(where: { $0.tabs.model(id) != nil }),
            !isDeleting(source.id), !isDeleting(selectedSpaceID),
            sourceSpaceID == nil || sourceSpaceID == source.id,
            let destination = shownSpace
        else { return false }
        return commitTabMove(
            id, from: .init(space: source), into: .init(space: destination),
            to: placement, folderID: folderID, before: destinationTabID)
    }

    @discardableResult
    func moveTab(
        _ id: UUID, matching assignment: BrowserSpaceRuntimeAssignment, to placement: TabPlacement,
        folderID: UUID? = nil, before destinationTabID: UUID? = nil
    ) -> Bool {
        showsSpace(matching: assignment)
            && spaceModel(matching: assignment)?.shownTab(id) != nil
            && moveSessionTab(id, in: assignment.spaceID, to: placement, folderID: folderID, before: destinationTabID)
    }

    @discardableResult
    func moveTab(
        _ item: BrowserTabDragItem, to placement: TabPlacement, folderID: UUID? = nil,
        before destinationTabID: UUID? = nil, matching destinationAssignment: BrowserSpaceRuntimeAssignment
    ) -> Bool {
        spaceModel(matching: item.spaceAssignment)?.shownTab(item.tabID) != nil
            && showsSpace(matching: destinationAssignment)
            && commitTabMove(
                item.tabID, from: item.spaceAssignment, into: destinationAssignment,
                to: placement, folderID: folderID, before: destinationTabID)
    }

    /// Moves a tab dragged from another Space into `gap` of the shown one, all at once or not at all.
    /// - Returns: Whether the core took it there. It is refused for a row that is gone.
    func moveTab(
        _ item: BrowserTabDragItem, into assignment: BrowserSpaceRuntimeAssignment, at gap: SidebarListGap
    ) -> Bool {
        guard item.spaceAssignment != assignment, showsSpace(matching: assignment),
            spaceModel(matching: item.spaceAssignment)?.shownTab(item.tabID) != nil,
            let sidebar = spaceModel(matching: assignment)?.sidebar
        else { return false }
        let list = gap.folderID.map(sidebar.inside) ?? sidebar.section(gap.section)
        let row = list.rows.first { $0.id == gap.beforeRowID }
        guard gap.beforeRowID == nil || row != nil else { return false }
        let isFolder = row?.kind.opensList == true
        return commitTabMove(
            item.tabID, from: item.spaceAssignment, into: assignment, to: gap.section, folderID: gap.folderID,
            before: isFolder ? nil : row.map { $0.members.first ?? $0.id }, beforeFolderID: isFolder ? row?.id : nil)
    }

    /// Drops tabs lifted from the shown Space into one of its lists. A tab alone leaves its split, and a whole split moves
    /// together.
    /// - Returns: Whether the core took them, even where they already lay there.
    @discardableResult
    func placeTabs(_ ids: [UUID], at gap: SidebarListGap, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        showsSpace(matching: assignment)
            && family.perform(placement(of: ids, at: gap, in: assignment.spaceID), from: self) != nil
    }

    /// Whether `placeTabs` would move them, asked without changing anything.
    func canPlaceTabs(_ ids: [UUID], at gap: SidebarListGap, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool
    {
        showsSpace(matching: assignment)
            && family.canSend(placement(of: ids, at: gap, in: assignment.spaceID), from: self)
    }

    private func placement(of ids: [UUID], at gap: SidebarListGap, in spaceID: UUID) -> PlaceSidebarLift {
        PlaceSidebarLift(
            workspaceID: family.workspaceID, windowID: windowID, spaceID: spaceID,
            selection: TabSelection(tabIDs: ids, folderIDs: [], memberTabIDs: ids),
            destination: .sidebarListGap(gap))
    }

    func canMoveTab(_ id: UUID, from sourceSpaceID: UUID, into destinationSpaceID: UUID) -> Bool {
        !isDeleting(sourceSpaceID) && !isDeleting(destinationSpaceID) && sourceSpaceID != destinationSpaceID
            && spaceModel(sourceSpaceID)?.shownTab(id) != nil && spaceModel(destinationSpaceID) != nil
            && family.canSend(
                MoveTabToSpace(
                    workspaceID: family.workspaceID, windowID: windowID, spaceID: sourceSpaceID, tabID: id,
                    destinationSpaceID: destinationSpaceID, placement: nil, folderID: nil, beforeTabID: nil,
                    beforeFolderID: nil),
                from: self)
    }

    func canMoveTab(
        _ id: UUID, matching sourceAssignment: BrowserSpaceRuntimeAssignment,
        into destinationAssignment: BrowserSpaceRuntimeAssignment
    ) -> Bool {
        spaceModel(matching: sourceAssignment)?.shownTab(id) != nil
            && spaceModel(matching: destinationAssignment) != nil
            && canMoveTab(id, from: sourceAssignment.spaceID, into: destinationAssignment.spaceID)
    }

    @discardableResult
    func moveTab(_ id: UUID, from sourceSpaceID: UUID, into destinationSpaceID: UUID) -> Bool {
        guard !isDeleting(sourceSpaceID), !isDeleting(destinationSpaceID),
            let source = spaceModel(sourceSpaceID), source.shownTab(id) != nil,
            let destination = spaceModel(destinationSpaceID)
        else { return false }
        return commitTabMove(
            id, from: .init(space: source), into: .init(space: destination), to: nil, folderID: nil, before: nil)
    }

    @discardableResult
    func moveTab(
        _ id: UUID, matching sourceAssignment: BrowserSpaceRuntimeAssignment,
        into destinationAssignment: BrowserSpaceRuntimeAssignment
    ) -> Bool {
        canMoveTab(id, matching: sourceAssignment, into: destinationAssignment)
            && moveTab(id, from: sourceAssignment.spaceID, into: destinationAssignment.spaceID)
    }

    /// Consumes a one-shot activation token for a followed cross-Space move.
    @discardableResult
    func consumeMovedTabActivation() -> Bool {
        guard let activation = pendingMovedTabActivation else { return false }
        pendingMovedTabActivation = nil
        return shownTabAssignment == activation
    }

    @discardableResult
    func duplicateTab(_ id: UUID, in spaceID: UUID) -> UUID? {
        let cmd = DuplicateTab(
            workspaceID: family.workspaceID, windowID: windowID, spaceID: spaceID,
            tabID: id, placement: nil, shows: true)
        return sendCopying(cmd, in: spaceID)?.first?.copyTabID
    }

    @discardableResult
    func duplicateTab(_ id: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> UUID? {
        spaceModel(matching: assignment)?.shownTab(id) != nil ? duplicateTab(id, in: assignment.spaceID) : nil
    }

    @discardableResult
    func duplicateSelectedTab() -> UUID? {
        guard let space = shownSpace, let tab = shownTab else { return nil }
        return duplicateTab(tab.id, in: space.id)
    }

    private func commitTabMove(
        _ id: UUID, from source: BrowserSpaceRuntimeAssignment, into destination: BrowserSpaceRuntimeAssignment,
        to placement: TabPlacement?, folderID: UUID?, before destinationTabID: UUID?, beforeFolderID: UUID? = nil
    ) -> Bool {
        if source == destination, let placement {
            // The core takes a tab out of its split for a section that keeps none.
            return moveSessionTab(id, in: source.spaceID, to: placement, folderID: folderID, before: destinationTabID)
        }
        guard spaceModel(source.spaceID) != nil, let target = spaceModel(destination.spaceID),
            family.perform(
                MoveTabToSpace(
                    workspaceID: family.workspaceID, windowID: windowID, spaceID: source.spaceID, tabID: id,
                    destinationSpaceID: destination.spaceID, placement: placement, folderID: folderID,
                    beforeTabID: destinationTabID, beforeFolderID: beforeFolderID),
                from: self) != nil
        else { return false }
        if selectedSpaceID == destination.spaceID, selectedTabID(in: destination.spaceID) == id {
            pendingMovedTabActivation = BrowserTabRuntimeAssignment(
                tabID: id, spaceID: destination.spaceID, profileID: target.profileID)
        }
        return true
    }

    private func showsSpace(matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        selectedSpaceID == assignment.spaceID && spaceModel(matching: assignment) != nil
    }
}

// MARK: - Split Groups

extension BrowserStore {
    /// Joins a dragged tab to `targetTabID`'s split; refuses cross-Space drags.
    @discardableResult
    func addTabToSplit(_ item: BrowserTabDragItem, joining targetTabID: UUID, at memberIndex: Int?) -> Bool {
        showsSpace(matching: item.spaceAssignment)
            && sendCopying(
                joinCommand(item.tabID, joining: targetTabID, in: item.spaceID, index: memberIndex),
                in: item.spaceID) != nil
    }

    /// Whether `addTabToSplit` would join the dragged tab, asked without changing anything.
    func canJoinSplit(_ item: BrowserTabDragItem, joining targetTabID: UUID) -> Bool {
        showsSpace(matching: item.spaceAssignment) && item.tabID != targetTabID
            && family.canSend(joinCommand(item.tabID, joining: targetTabID, in: item.spaceID), from: self)
    }

    @discardableResult
    func removeTabFromSplit(_ tabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        showsSpace(matching: assignment)
            && family.send(
                LeaveSplit(workspaceID: family.workspaceID, spaceID: assignment.spaceID, tabID: tabID), from: self)
    }

    @discardableResult
    func moveSplitMember(_ tabID: UUID, by offset: Int, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        showsSpace(matching: assignment)
            && family.send(
                StepSplitMember(
                    workspaceID: family.workspaceID, spaceID: assignment.spaceID, tabID: tabID, offset: offset),
                from: self)
    }

    func canMoveSplitMember(_ tabID: UUID, by offset: Int, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        showsSpace(matching: assignment)
            && family.canSend(
                StepSplitMember(
                    workspaceID: family.workspaceID, spaceID: assignment.spaceID, tabID: tabID, offset: offset),
                from: self)
    }

    @discardableResult
    func dissolveSplit(containing tabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        guard let space = spaceModel(matching: assignment), let groupID = space.shownTab(tabID)?.splitGroupID else {
            return false
        }
        return family.send(
            DissolveSplit(workspaceID: family.workspaceID, spaceID: space.id, groupID: groupID), from: self)
    }

    /// The part of the width each of the `count` cards `spaceID` shows has, as the person last left their dividers.
    func splitShares(of count: Int, in spaceID: UUID) -> [CGFloat] {
        if count > 1, let shares = windowModel?.cards(in: spaceID)?.columnShares, shares.count == count {
            let sum = shares.reduce(0, +)
            if sum > 0.01 { return shares.map { CGFloat($0 / sum) } }
        }
        return Array(repeating: 1 / CGFloat(max(1, count)), count: count)
    }

    var nextSplitJoinCandidate: UUID? { (try? core.query(SplitJoinCandidate(windowID: windowID)))?.tabID }

    func canSplitTabWithSelectedTab(_ tabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        let item = BrowserTabDragItem(tabID: tabID, spaceID: assignment.spaceID, profileID: assignment.profileID)
        return selectedTabID(in: assignment.spaceID).map { canJoinSplit(item, joining: $0) } ?? false
    }

    @discardableResult
    func splitTabWithSelectedTab(_ tabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        guard canSplitTabWithSelectedTab(tabID, matching: assignment),
            let selectedTabID = selectedTabID(in: assignment.spaceID)
        else { return false }
        return addTabToSplit(
            .init(tabID: tabID, spaceID: assignment.spaceID, profileID: assignment.profileID),
            joining: selectedTabID, at: nil)
    }

    @discardableResult
    func openLinkInSplit(
        url: URL, joining targetTabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment
    ) -> UUID? {
        guard canOpenLinkInSplit(joining: targetTabID, matching: assignment) else { return nil }
        let openedID = UUID()
        let cmd = OpenLinkInSplit(
            workspaceID: family.workspaceID, windowID: windowID, spaceID: assignment.spaceID,
            tabID: openedID, targetTabID: targetTabID, address: url.absoluteString)
        return sendCopying(cmd, in: assignment.spaceID) != nil ? openedID : nil
    }

    /// Opens `url` in a split with the tab on show, where the core allows one.
    func openBesideShownTab(_ url: URL) -> Bool {
        guard let space = shownSpace, let shown = shownTab else { return false }
        return openLinkInSplit(url: url, joining: shown.id, matching: BrowserSpaceRuntimeAssignment(space: space))
            != nil
    }

    /// Where the core's address rules for the shown Space take what a person typed.
    func resolvedAddress(_ input: String) -> URL? {
        let query = ResolveAddress(workspaceID: family.workspaceID, spaceID: shownSpace?.id, input: input)
        return (try? core.query(query))?.url.flatMap(URL.init(string:))
    }

    /// Probes the core without committing so context menus omit unsupported split-link items.
    func canOpenLinkInSplit(joining tabID: UUID, matching assignment: BrowserSpaceRuntimeAssignment) -> Bool {
        guard showsSpace(matching: assignment), spaceModel(matching: assignment)?.shownTab(tabID) != nil else {
            return false
        }
        let cmd = OpenLinkInSplit(
            workspaceID: family.workspaceID, windowID: windowID, spaceID: assignment.spaceID,
            tabID: UUID(), targetTabID: tabID, address: OpenLinkInSplit.probeAddress)
        return family.canSend(cmd, from: self)
    }

    var splitLinkHost: BrowserSplitLinkHost {
        BrowserSplitLinkHost(
            canOpenLink: { [weak self] in self?.canOpenLinkInSplit(joining: $0, matching: $1) ?? false },
            openLink: { [weak self] in self?.openLinkInSplit(url: $0, joining: $1, matching: $2) })
    }

    private func joinCommand(_ tabID: UUID, joining target: UUID, in spaceID: UUID, index: Int? = nil) -> JoinSplit {
        JoinSplit(
            workspaceID: family.workspaceID, windowID: windowID, spaceID: spaceID,
            tabID: tabID, targetTabID: target, index: index)
    }
}

// MARK: - Selection

extension BrowserStore {
    func selectSpace(_ id: UUID) {
        guard id != selectedSpaceID, !isDeleting(id), spaceModel(id) != nil else { return }
        selectPresentedSpace(id)
    }

    func selectTab(_ id: UUID) {
        guard let space = shownSpace, activateSessionTab(id, in: space.id) else { return }
    }

    func selectDismissalFallback(afterDismissing id: UUID) {
        guard let space = shownSpace else { return }
        dismissShownTab(id, in: space.id)
    }
}
