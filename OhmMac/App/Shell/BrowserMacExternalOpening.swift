import AppKit
import OhmPageProbe

@MainActor
final class BrowserMacExternalOpening {
    struct LinkDestination {
        let window: ReopenedWindow
        let assignment: BrowserSpaceRuntimeAssignment
    }

    private unowned let application: BrowserMacApplication
    private unowned let windows: BrowserMacWindows

    init(application: BrowserMacApplication, windows: BrowserMacWindows) {
        self.application = application
        self.windows = windows
    }

    func open(_ urls: [URL], handoff: PageReference? = nil, isHandoff: Bool = false) async {
        let documents = urls.filter(\.isFileURL)
        if !documents.isEmpty { await openDocuments(documents) }
        for url in urls where !url.isFileURL { await openLink(url, handoff: handoff, isHandoff: isHandoff) }
    }

    @discardableResult
    func openLink(_ url: URL, handoff: PageReference? = nil, isHandoff: Bool = false) async -> Bool {
        if !isHandoff, handoff == nil, BrowserAppPreferenceStore.shared.opensExternalLinksInMiniWindow,
            let (placement, space) = await space(for: url)
        {
            let source = placement.windowID.flatMap(application.windowCoordinator.existingModel)?.pages
            let request = BrowserQuickWindowRequest(
                url: url, spaceAssignment: BrowserSpaceRuntimeAssignment(space: space),
                targetWindowID: placement.windowID)
            // With no window open the page belongs to the app, and a window opens only to keep it as a tab.
            if windows.openQuickWindow(request, from: source ?? application.pages) { return true }
        }
        guard let destination = await destination(for: url),
            let request = preparedWindow(destination.window.windowID, opens: destination.window.opensWindow),
            application.openExternalLink(url, in: destination.assignment, window: request.id)
        else { return false }
        present(request)
        if let handoff, let model = application.windowCoordinator.existingModel(for: request.id) {
            BrowserHandoff.resume(handoff, in: model.pages, access: application.spaceAccess)
        }
        return true
    }

    func openDocuments(_ urls: [URL]) async {
        let browser = application.browser
        guard
            let placement = try? browser.core.query(RouteLocalDocument(windowIDs: application.stackedWindowIDs)),
            let spaceID = placement.spaceID, let space = browser.spaceModel(spaceID)
        else { return }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        guard await application.spaceAccess.unlock(space),
            let request = preparedWindow(placement.windowID, opens: placement.opensWindow),
            let model = application.windowCoordinator.existingModel(for: request.id),
            model.browser.spaceModel(matching: assignment) != nil
        else { return }
        BrowserCommandActions(
            browser: model.browser, pages: model.pages, chrome: model.chrome, windows: windows,
            spaceAccess: application.spaceAccess, targetWindowID: model.id
        ).openLocalDocuments(urls, in: assignment)
        present(request)
    }

    func destination(for url: URL) async -> LinkDestination? {
        // The core has a Mini Window of the link's own in mind where none is open. Unless the person chose those, a
        // link opens as a tab, in the window a click in the Dock would bring back.
        guard let (placement, space) = await space(for: url),
            let window = placement.windowID.map({ ReopenedWindow(windowID: $0, opensWindow: placement.opensWindow) })
                ?? (try? application.browser.core.query(WindowToReopen(windowIDs: application.stackedWindowIDs)))
        else { return nil }
        return LinkDestination(window: window, assignment: BrowserSpaceRuntimeAssignment(space: space))
    }

    /// The unlocked Space the core opens a link from another app in.
    private func space(for url: URL) async -> (placement: ExternalLinkPlacement, space: SpaceModel)? {
        let browser = application.browser
        guard
            let placement = try? browser.core.query(
                RouteExternalLink(windowIDs: application.stackedWindowIDs, url: url.absoluteString)),
            let spaceID = placement.spaceID, let space = browser.spaceModel(spaceID)
        else { return nil }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        guard await application.spaceAccess.unlock(space), let current = browser.spaceModel(matching: assignment)
        else { return nil }
        return (placement, current)
    }

    private func preparedWindow(_ windowID: UUID?, opens: Bool) -> BrowserMacWindowRequest? {
        guard let windowID else { return nil }
        let request = BrowserMacWindowRequest.reopening(windowID)
        let model =
            opens
            ? application.windowCoordinator.model(for: request)
            : application.windowCoordinator.existingModel(for: windowID)
        return model != nil ? request : nil
    }

    private func present(_ request: BrowserMacWindowRequest) {
        windows.open(request, activation: .key)
    }
}
