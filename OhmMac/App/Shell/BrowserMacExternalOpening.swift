import AppKit

@MainActor
final class BrowserMacExternalOpening {
    struct LinkDestination {
        let placement: ExternalLinkPlacement
        let assignment: BrowserSpaceRuntimeAssignment
    }

    private unowned let application: BrowserMacApplication
    private unowned let windows: BrowserMacWindows

    init(application: BrowserMacApplication, windows: BrowserMacWindows) {
        self.application = application
        self.windows = windows
    }

    func open(_ urls: [URL]) async {
        let documents = urls.filter(\.isFileURL)
        if !documents.isEmpty { await openDocuments(documents) }
        for url in urls where !url.isFileURL { await openLink(url) }
    }

    @discardableResult
    func openLink(_ url: URL) async -> Bool {
        guard let destination = await destination(for: url),
            let request = preparedWindow(destination.placement.windowID, opens: destination.placement.opensWindow),
            application.openExternalLink(url, in: destination.assignment, window: request.id)
        else { return false }
        present(request)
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
        let browser = application.browser
        guard
            let placement = try? browser.core.query(
                RouteExternalLink(windowIDs: application.stackedWindowIDs, url: url.absoluteString)),
            let spaceID = placement.spaceID, let space = browser.spaceModel(spaceID)
        else { return nil }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        guard await application.spaceAccess.unlock(space), browser.spaceModel(matching: assignment) != nil else {
            return nil
        }
        return LinkDestination(placement: placement, assignment: assignment)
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
