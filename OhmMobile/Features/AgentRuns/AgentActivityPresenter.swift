import ActivityKit
import Foundation
import OSLog
import Observation

/// Keeps Live Activity preferences in sync with `UserDefaults`, the shared Keychain (for the notice extension), and
/// running activities.
@Observable
@MainActor
final class AgentActivityPreferences {
    // MARK: - Static Variables

    static let shared = AgentActivityPreferences()

    // MARK: - Variables

    var settings: AgentActivitySettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: defaults)
            syncSharedPreference(settings)
            onChange?(settings)
        }
    }

    @ObservationIgnored var onChange: ((AgentActivitySettings) -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let syncSharedPreference: @MainActor (AgentActivitySettings) -> Void
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: (any NSObjectProtocol)?

    // MARK: - Initializers

    init(
        defaults: UserDefaults = .standard,
        syncSharedPreference: @escaping @MainActor (AgentActivitySettings) -> Void =
            AgentActivityPreferences.writeSharedIfAllowed
    ) {
        self.defaults = defaults
        self.syncSharedPreference = syncSharedPreference
        let loaded = AgentActivitySettings.load(from: defaults)
        self.settings = loaded
        syncSharedPreference(loaded)
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    // MARK: - Mutators

    func reset() { settings = .standard }

    private func reload() {
        let stored = AgentActivitySettings.load(from: defaults)
        if stored != settings { settings = stored }
    }

    private static func writeSharedIfAllowed(_ settings: AgentActivitySettings) {
        guard !BrowserLaunchEnvironment.current.requiresIsolation else { return }
        settings.writeShared()
    }
}

/// Keeps the one Live Activity in line with the ledger: updated in place for as long as it lives, whichever launch of
/// Ohm made it.
@MainActor
final class AgentActivityPresenter {
    // MARK: - Static Variables

    private nonisolated static let logger = Logger(subsystem: "app.ohm.browser", category: "AgentActivity")

    // MARK: - Variables

    private let readSettings: () -> AgentActivitySettings
    private var ledger: AgentRunLedger?
    private var lastTrigger: AgentActivitySettings.Trigger?

    var hasOpenRuns: Bool { ledger?.hasOpenRuns == true }

    // MARK: - Initializers

    init(readSettings: @escaping () -> AgentActivitySettings = { AgentActivitySettings.load() }) {
        self.readSettings = readSettings
    }

    // MARK: - Actions

    /// Brings the activity in line with `reports`, and returns when to look again though nothing changed. Only an app
    /// in the foreground may start one, so `canStart` says whether it is.
    func present(
        _ reports: [AgentRunReport], from macs: Set<UUID>?, replies: AgentRunReplies, canStart: Bool,
        engagedChatIDs: Set<UUID> = [], isRead: (AgentRun) -> Bool
    ) async -> Date? {
        let settings = readSettings()
        guard settings.isEnabled else {
            lastTrigger = settings.trigger
            await clear()
            return nil
        }
        let filtered = settings.filter(reports, engagedChatIDs: engagedChatIDs)
        let triggerChanged = lastTrigger != nil && lastTrigger != settings.trigger
        lastTrigger = settings.trigger
        if triggerChanged, !filtered.contains(where: { $0.runs.contains(where: \.isOpen) }) {
            ledger = nil
            await Self.perform(.clear, canStart: false)
            return nil
        }
        let shown = Self.shown()
        var ledger = triggerChanged ? AgentRunLedger() : (self.ledger ?? AgentRunLedger(card: shown.card))
        ledger.take(filtered, from: macs, replies: replies)
        let step = ledger.step(
            from: shown.card, isOver: shown.isOver, doneLife: settings.doneDuration.seconds, settings: settings,
            isRead: isRead)
        self.ledger = ledger
        await Self.perform(step, canStart: canStart)
        return ledger.nextLook()
    }

    /// Takes the activity away and forgets every run, as when AI is turned off.
    func clear() async {
        ledger = nil
        await Self.perform(.clear, canStart: false)
    }

    // MARK: - Actions - ActivityKit

    /// The card on screen, and whether it was ended and only waits to be taken away.
    private nonisolated static func shown() -> (card: AgentActivity.ContentState?, isOver: Bool) {
        let activities = Activity<AgentActivity>.activities
        if let live = activities.first(where: isLive) { return (live.content.state, false) }
        return (activities.first { $0.activityState == .ended }?.content.state, true)
    }

    private nonisolated static func isLive(_ activity: Activity<AgentActivity>) -> Bool {
        [.active, .stale].contains(activity.activityState)
    }

    private nonisolated static func perform(_ step: AgentRunLedger.Step, canStart: Bool) async {
        let activities = Activity<AgentActivity>.activities
        let live = activities.first(where: isLive)
        // Only one is ever live, so any other is left over.
        var leftovers = live == nil ? [] : activities.filter { $0.id != live?.id }
        switch step {
        case .leave: break
        case .show(let state):
            if let live {
                await update(live, to: state)
            } else if canStart, start(state) {
                leftovers = activities
            }
        case .settle(let state):
            if let live { await update(live, to: state) }
        case .end(let state, let life):
            await live?.end(content(of: state), dismissalPolicy: .after(.now.addingTimeInterval(life)))
        case .clear: leftovers = activities
        }
        for leftover in leftovers { await leftover.end(nil, dismissalPolicy: .immediate) }
    }

    private nonisolated static func start(_ state: AgentActivity.ContentState) -> Bool {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
        do {
            _ = try Activity.request(attributes: AgentActivity(), content: content(of: state))
            return true
        } catch {
            logger.error("Couldn't start the Live Activity: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Updates `activity` when it would read differently, or when what it reads is confirmed anew.
    private nonisolated static func update(
        _ activity: Activity<AgentActivity>, to state: AgentActivity.ContentState
    ) async {
        let (now, next) = (activity.content, content(of: state))
        let gained = next.staleDate?.timeIntervalSince(now.staleDate ?? .distantPast) ?? 0
        guard
            now.state.outline != state.outline || gained > AgentActivity.ContentState.freshness / 3
                || (next.staleDate == nil) != (now.staleDate == nil)
        else { return }
        await activity.update(next)
    }

    private nonisolated static func content(
        of state: AgentActivity.ContentState
    ) -> ActivityContent<AgentActivity.ContentState> {
        ActivityContent(
            state: state, staleDate: state.staleAt,
            relevanceScore: state.lead.state == .needsYou ? 100 : 50)
    }
}
