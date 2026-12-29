import AppKit
import Foundation

/// The desktop half of an engine adapter for one page: the wiring the engine
/// needs into the page it hosts, and the page controllers only that engine can
/// build. The engine's binding builds it when the core asks the engine to
/// create a page. `BrowserPage` holds one and reaches its engine only through
/// it and the `BrowserPageEngine` port.
@MainActor
protocol BrowserPageEngineAdapter: EngineHostedPage {
    var engine: any BrowserPageEngine { get }
    /// The page's direct path to its engine: going back, reloading, finding
    /// text, capturing and exporting the page, and carrying Ohm's site
    /// decisions to it.
    var enginePage: EnginePage { get }

    var linkHover: BrowserLinkHoverController? { get }
    var linkDrag: BrowserLinkDragController? { get }
    var pictureInPicture: (any BrowserPagePictureInPictureController)? { get }
    var readerModeSession: BrowserReaderModeSession? { get }
    var faviconSession: BrowserFaviconSession? { get }
    var isContentBlockingActive: Bool { get }
    /// Tells the core what the page's engine shows and what its navigations
    /// do, once the adapter is attached to its page.
    var reporter: EnginePageReporter? { get }
    /// Evaluates a credential fill in the document that asked for it, for an
    /// engine whose bridges are not installed through `contentScripting`.
    var credentialEvaluator: BrowserCredentialSession.Evaluate? { get }
    /// Evaluates in the credential bridge of the page's current main
    /// document, for an engine whose bridges are not installed through
    /// `contentScripting`.
    var credentialMainFrameEvaluator: BrowserCredentialSession.EvaluateInMainFrame? { get }
    /// The page's main document as whole-page translation rewrites it, or
    /// nil for an engine that does not translate whole pages.
    var translationDocument: BrowserTranslationDocument? { get }

    /// Builds the page's Media Session coordinator: over Ohm's bridge in the
    /// page, or over an engine that reports the session itself.
    func makeMediaSessionCoordinator(
        for page: BrowserPage,
        store: BrowserMediaSessionStore
    ) -> BrowserMediaSessionPageCoordinator?
    /// Wires the engine's delegates, bridges and observers to `page`, once.
    func attach(to page: BrowserPage, allowsCredentialAccess: Bool)
    /// Releases everything `attach` installed. The page is going away.
    func detach(from page: BrowserPage)

    /// Whether the engine is there to draw the page, or its view says why not.
    var canDraw: Bool { get }

    /// Whether the engine's view can stay on screen a moment after the page
    /// leaves the engine; see `leaveView(in:)`.
    var leavesViewBehind: Bool { get }
    /// Leaves the engine's view in `cover` as the page moves to another
    /// engine, before `detach`, until a picture of it takes its place.
    func leaveView(in cover: BrowserPageEngineCover)

    /// Lets the engine view take part in restoring the page's editing focus.
    func install(_ focusRestoration: BrowserWebFocusRestorationController)
    /// Starts reporting the person's input in the page as `.userActivity`.
    func monitorUserActivity(for page: BrowserPage)
    func styleVisitedLinks(history: [HistoryEntryState]) async
    /// Runs after a change to one of the page's site permissions reached the
    /// engine, so bridges the adapter runs inside the page follow it.
    func sitePermissionDidChange(_ permission: SitePermission, on page: BrowserPage)
    func setPrivateBrowsing(_ isPrivate: Bool)
}

extension BrowserPageEngineAdapter {
    var canDraw: Bool { true }
    var leavesViewBehind: Bool { false }
    func leaveView(in cover: BrowserPageEngineCover) {}
}

/// The page's PiP lifecycle follows tab presentation, regardless of which
/// engine owns the video and its floating window. The controller asks for
/// automatic entry for a tab, app or desktop switch, and withdraws a request
/// still pending as the tab returns. A video already floating returns to the page
/// because the core ends it once a window shows the page again.
@MainActor
protocol BrowserPagePictureInPictureController: BrowserAutomaticPictureInPictureClient {
    var canRestoreSource: Bool { get }
    var protectsPageResidency: Bool { get }
    func enterPictureInPicture()
    func exitPictureInPicture()
    func requestAutomaticEntry(
        for trigger: BrowserAutomaticPictureInPictureCoordinator.Trigger,
        authorize: @escaping @MainActor () -> Bool
    )
    func returnToTab(reconcileLateEntry: @escaping @MainActor () -> Void)
    func navigationDidCommit()
    func nativePresentationDidChange(isActive: Bool)
    func invalidate()
}

extension BrowserPagePictureInPictureController {
    var commandTitle: String {
        isPictureInPictureActive
            ? String(localized: "Exit Picture in Picture") : String(localized: "Enter Picture in Picture")
    }

    var commandSymbol: String { isPictureInPictureActive ? "pip.exit" : "pip.enter" }

    var canTogglePictureInPicture: Bool {
        isPictureInPictureActive || canAutomaticallyEnterPictureInPicture(includesMuted: true)
    }

    func enterPictureInPicture() {
        BrowserAutomaticPictureInPictureCoordinator.shared.requestManualEntry(from: self)
    }

    /// The desktop player has one presentation across all windows. Restore
    /// it just as its Return to Tab control does, independent of redocking.
    func exitPictureInPicture() {
        guard isPictureInPictureActive else { return }
        NSApp.windows.compactMap { $0 as? BrowserPictureInPictureWindow }.first(where: \.isVisible)?.onRestore()
    }

    var canRestoreSource: Bool { false }
    var protectsPageResidency: Bool { false }
    func navigationDidCommit() {}
    func nativePresentationDidChange(isActive: Bool) {}
}
