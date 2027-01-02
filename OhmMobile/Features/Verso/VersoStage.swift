import Foundation

// MARK: - Types

/// What a window's stage asks before it moves. The core owns tabs and Spaces and `AskSessionStore` owns runs, so the
/// stage asks them each time and keeps no copy. A run is a `BrowserAskThread`, named by its own `id`.
@MainActor
protocol VersoPlace {
    /// The web tab the window shows, or nil while its Space has none.
    var shownWebTabID: UUID? { get }
    var shownSpaceID: UUID { get }
    /// False in Private Browsing, in a locked Space and with Ohm's AI off.
    var offersAgents: Bool { get }
    /// The run about the shown page, if there is one the window may show.
    var pageRunID: UUID? { get }

    /// Whether the run is still here and touches no locked Space.
    func canShow(run id: UUID) -> Bool
    /// Whether the run can show and a Mac offers its screen for it.
    func canDrive(run id: UUID) -> Bool
    /// The run that gave `id` its work or that it was asked beside, if the window may show it.
    func parentRunID(of id: UUID) -> UUID?
}

/// The one thing a window shows. Nothing else says whether tabs, Agents or a Mac's screen are up.
///
/// A move that can't be made leaves the window where it is. When what it shows goes away, it falls back one step at a
/// time: from a Mac's screen to its run, to every agent, to the page, and to the tabs where there is no page.
enum VersoStage: Hashable, Sendable {
    /// A web tab.
    case web(UUID)
    /// A Space's tabs, Private Browsing's included.
    case tabs(UUID)
    /// Every agent on every Mac and on this device.
    case agents
    /// One run.
    case chat(UUID)
    /// The screen or page a run works in, under the person's finger.
    case drive(UUID)

    enum Move: Hashable, Sendable {
        /// The browser or Ask changed under the window.
        case follow
        /// The shown tab: ↺ Page, a tab picked in the overview, or a link opened from a chat.
        case page
        case tabs
        /// ✦ on a page: the run about it, or else every agent.
        case agents
        /// A row, a notification, the Dynamic Island, a banner or the approval lip.
        case chat(UUID)
        case drive(UUID)
        /// The chevron, the edge swipe or Hand Back.
        case back
    }

    /// Whether this stage shows Agents, a chat, or a live Mac screen rather than web tabs.
    var isAgentsStage: Bool {
        switch self {
        case .agents, .chat, .drive: true
        case .web, .tabs: false
        }
    }

    // MARK: - Actions - Moves

    /// Where `move` takes the window.
    @MainActor
    func after(_ move: Move, in place: some VersoPlace) -> VersoStage {
        let next = destination(of: move, in: place)
        return next.settled(in: place) == next ? next : settled(in: place)
    }

    @MainActor
    private func destination(of move: Move, in place: some VersoPlace) -> VersoStage {
        switch move {
        case .follow: self
        case .page: Self.page(in: place)
        case .tabs: .tabs(place.shownSpaceID)
        case .agents: place.pageRunID.map(Self.chat) ?? .agents
        case .chat(let id): .chat(id)
        case .drive(let id): .drive(id)
        case .back: previous(in: place)
        }
    }

    @MainActor
    private func previous(in place: some VersoPlace) -> VersoStage {
        switch self {
        case .drive(let id): .chat(id)
        case .chat(let id): place.parentRunID(of: id).map(Self.chat) ?? .agents
        case .agents, .tabs, .web: Self.page(in: place)
        }
    }

    // MARK: - Actions - Settling

    /// The nearest stage to this one that `place` allows.
    @MainActor
    private func settled(in place: some VersoPlace) -> VersoStage {
        switch self {
        case .web: Self.page(in: place)
        case .tabs: .tabs(place.shownSpaceID)
        case .agents, .chat, .drive: place.offersAgents ? settledRun(in: place) : Self.page(in: place)
        }
    }

    @MainActor
    private func settledRun(in place: some VersoPlace) -> VersoStage {
        switch self {
        case .drive(let id) where !place.canDrive(run: id): Self.chat(id).settledRun(in: place)
        case .chat(let id) where !place.canShow(run: id): .agents
        default: self
        }
    }

    @MainActor
    private static func page(in place: some VersoPlace) -> VersoStage {
        place.shownWebTabID.map(Self.web) ?? .tabs(place.shownSpaceID)
    }
}
