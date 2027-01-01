import Foundation

/// What the window's stage asks of its browser and of Ask.
extension MobileBrowserRootModel: VersoPlace {
    // MARK: - Variables

    /// A Space may still hold the Agents tab that the Mac shows, which is no page here.
    var shownWebTabID: UUID? { browser.shownTab.flatMap { $0.nativeView == .ask ? nil : $0.id } }
    var shownSpaceID: UUID { browser.shownSpace?.id ?? browser.selectedSpaceID }
    var offersAgents: Bool {
        OhmAIFeatures.shared.isEnabled && !browser.isPrivateBrowsing && !selectedSpaceIsLocked
    }
    var pageRunID: UUID? {
        guard offersAgents, let tabID = shownWebTabID,
            let run = askStore?.chat(besideTab: tabID, in: shownSpaceID), !run.isSettled
        else { return nil }
        return run.id
    }

    // MARK: - Actions - Runs

    func canShow(run id: UUID) -> Bool { askStore?.visibleThreadMetadata(id)?.isArchived == false }

    func canDrive(run id: UUID) -> Bool {
        guard let askStore, let run = askStore.visibleThreadMetadata(id), !run.isArchived else { return false }
        return run.remoteSessionID != nil && askStore.takeover.allowsRemoteTakeover(on: run.hostDeviceID)
    }

    /// A fork stands by itself, so Back from one goes to every agent.
    func parentRunID(of id: UUID) -> UUID? {
        guard let askStore, let run = askStore.visibleThreadMetadata(id), !run.isFork else { return nil }
        return askStore.origin(of: run)?.chat?.id
    }
}
