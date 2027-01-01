import Foundation
import Observation

/// A chat and a command line connection both leave their tabs with the Mac when they finish.
/// Only the owner's ID and the original idle time survive a change of lifetime.
@MainActor
final class AgentTabCleanup {
    // MARK: - Types

    private struct Idle {
        let since: ContinuousClock.Instant
        var task: Task<Void, Never>?
    }

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let defaults: UserDefaults
    private let now: () -> ContinuousClock.Instant
    private let sleepUntil: @MainActor (ContinuousClock.Instant) async -> Void
    private var preferences: (any NSObjectProtocol)?
    private var idle: [UUID: Idle] = [:]
    private var observingTabs = false
    private var stopped = false
    private var lifetime: AgentTabLifetime
    var closesAutomatically: Bool { lifetime.delay != nil }

    // MARK: - Initializers

    init(
        application: BrowserMacApplication, defaults: UserDefaults = AgentTabLifetime.defaults,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        sleepUntil: @escaping @MainActor (ContinuousClock.Instant) async -> Void = {
            try? await Task.sleep(until: $0, clock: .continuous)
        }
    ) {
        self.application = application
        self.defaults = defaults
        self.now = now
        self.sleepUntil = sleepUntil
        lifetime = AgentTabLifetime.current(in: defaults)
        preferences = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLifetime() }
        }
    }

    isolated deinit { stop() }

    // MARK: - Actions - Owners

    func follow(_ ask: AskSessionStore) {
        ask.onThreadActive = { [weak self] in self?.cancel($0) }
        ask.onThreadIdle = { [weak self] in self?.finished($0) }
        ask.onThreadOver = { [weak self] id in
            guard let self, closesAutomatically else { return }
            close(id)
        }
    }

    func stop() {
        stopped = true
        if let preferences { NotificationCenter.default.removeObserver(preferences) }
        preferences = nil
        for id in idle.keys { cancel(id) }
    }

    func cancel(_ id: UUID) {
        idle.removeValue(forKey: id)?.task?.cancel()
    }

    func finished(_ id: UUID) {
        guard !stopped,
            application.browser.spaceModels.contains(where: { space in
                space.tabs.models.contains { $0.agentID == id }
            })
        else { return }
        schedule(id, since: now())
        if !observingTabs { followTabs() }
    }

    /// Forget a timer, including the idle time kept for Never, once the last tab is kept or closed
    /// or its Space goes away.
    private func followTabs() {
        observingTabs = !idle.isEmpty
        guard observingTabs else { return }
        let owners = withObservationTracking {
            Set(application.browser.spaceModels.flatMap { $0.tabs.models.compactMap(\.agentID) })
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTabs() }
        }
        for id in idle.keys where !owners.contains(id) { cancel(id) }
    }

    // MARK: - Actions - Deadlines

    private func updateLifetime() {
        let choice = AgentTabLifetime.current(in: defaults)
        guard lifetime != choice else { return }
        lifetime = choice
        for (id, owner) in idle { schedule(id, since: owner.since) }
    }

    private func schedule(_ id: UUID, since start: ContinuousClock.Instant) {
        cancel(id)
        idle[id] = Idle(since: start)
        guard let delay = lifetime.delay else { return }
        let deadline = start + delay
        guard deadline > now() else { return close(id) }
        idle[id]?.task = Task { [weak self, sleepUntil] in
            guard !Task.isCancelled else { return }
            await sleepUntil(deadline)
            guard !Task.isCancelled else { return }
            self?.close(id)
        }
    }

    private func close(_ id: UUID) {
        cancel(id)
        OhmOhmBrowserBridge.closeFinishedTabs(of: id, in: application)
    }
}
