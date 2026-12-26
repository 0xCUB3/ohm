import CoreGraphics
import Foundation

/// What a window knew the moment the person asked to report a problem, frozen before the sheet covers it. What a private
/// window or a locked Space holds never gets in, so nothing in the sheet can add it.
struct ProblemReportDraft: Identifiable, Sendable {
    // MARK: - Types

    /// What a report may tell about the window it is made in.
    enum Privacy: Equatable, Sendable {
        case open
        case privateBrowsing
        case locked

        /// A window that shows no Space tells as little as a locked one.
        @MainActor
        init(browser: BrowserStore, spaceAccess: BrowserSpaceAccessController) {
            if browser.isPrivateBrowsing {
                self = .privateBrowsing
            } else if let space = browser.shownSpace, !spaceAccess.isLocked(space) {
                self = .open
            } else {
                self = .locked
            }
        }
    }

    // MARK: - Variables

    let id = UUID()
    let privacy: Privacy
    /// The page's site, which joins the report only when the person adds it.
    let siteHost: String?
    /// The page with its secret fields painted over, which goes along only when the person adds it.
    private(set) var screenshot: CGImage?
    private let about: BrowserAboutBuildInformation
    private let platform: ProblemReport.Platform
    private let osVersion: String
    private let layout: ProblemReport.Layout
    private let engine: EngineKind?
    private let contentBlocking: Bool?
    private let askSummary: ProblemReport.AskSummary?
    private let events: [ProblemReport.Event]

    // MARK: - Initializers

    init(
        privacy: Privacy, platform: ProblemReport.Platform, layout: ProblemReport.Layout,
        about: BrowserAboutBuildInformation = .current, engine: EngineKind? = nil, contentBlocking: Bool? = nil,
        link: BrowserCopiedLink? = nil, turn: BrowserAskTurn? = nil, events: [ProblemReport.Event] = []
    ) {
        let isOpen = privacy == .open
        self.privacy = privacy
        self.platform = platform
        self.layout = layout
        self.about = about
        self.engine = isOpen ? engine : nil
        self.contentBlocking = isOpen ? contentBlocking : nil
        siteHost = isOpen ? link?.url.flatMap { $0.webScheme == nil ? nil : $0.host() } : nil
        askSummary = isOpen ? turn.map(ProblemReport.AskSummary.init(turn:)) : nil
        self.events = isOpen ? events : []
        let system = ProcessInfo.processInfo.operatingSystemVersion
        osVersion = "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    }

    /// What the window of `browser` shows now, with `page` in front.
    @MainActor
    init(
        browser: BrowserStore, spaceAccess: BrowserSpaceAccessController, page: BrowserPlatformPage?,
        turn: BrowserAskTurn?, platform: ProblemReport.Platform, layout: ProblemReport.Layout,
        recorder: ProblemReportRecorder = .shared
    ) {
        var events = recorder.recent(excluding: spaceAccess.lockedSpaceIDs)
        // A page can show its failure long after the recorder let go of it.
        if let failure = page?.live.failure {
            let event = ProblemReportEvent.pageFailed(failure.error, code: failure.code)
            if !events.contains(where: { $0.event == event }) { events.append(.init(event: event, secondsAgo: 0)) }
        }
        // A page that failed to load shows no document, or still holds the one before it.
        let address = page?.live.failure?.url.flatMap(URL.init(string:)) ?? page?.live.documentURL
        self.init(
            privacy: Privacy(browser: browser, spaceAccess: spaceAccess), platform: platform, layout: layout,
            engine: page?.corePage.state?.engine,
            contentBlocking: SiteContentBlockingSwitch(
                core: browser.core, spaceID: browser.shownSpace?.id, url: address)?.blocks,
            link: address.map(browser.core.linkToCopy), turn: turn, events: events)
    }

    // MARK: - Actions

    /// Adds a picture of the page, unless the window is private or its Space is locked.
    mutating func attach(_ screenshot: CGImage?) {
        self.screenshot = privacy == .open ? screenshot : nil
    }

    /// The report with what the person wrote and chose to add.
    func report(note: String, includesSiteHost: Bool) -> ProblemReport {
        ProblemReport(
            about: about, platform: platform, osVersion: osVersion, engine: engine, contentBlocking: contentBlocking,
            layout: layout, siteHost: includesSiteHost ? siteHost : nil, askSummary: askSummary, events: events,
            note: note)
    }
}

// MARK: - Hashable

extension ProblemReportDraft: Hashable {
    static func == (one: Self, other: Self) -> Bool { one.id == other.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
