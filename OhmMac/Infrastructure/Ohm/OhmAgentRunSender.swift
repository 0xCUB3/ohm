import Foundation
import OSLog
import OhmCore

/// Keeps this Mac's runs in the person's iCloud while an iPhone or iPad is linked, so they are told of them wherever
/// they are, and takes the answers that come back when the device couldn't reach this Mac itself.
@MainActor
final class OhmAgentRunSender {
    // MARK: - Static Variables

    private static let logger = Logger(subsystem: "app.ohm.browser", category: "AgentRuns")
    private static let retryDelay: Duration = .seconds(30)
    /// Every write wakes the device with a quiet push, which iOS holds back from an app that gets many, and with them the
    /// one that says how it went. A device that has Ohm on screen hears of each step from this Mac itself.
    private static let progressInterval: Duration = .seconds(60)
    /// How often runs that go on are told again, which tells an agent long at one step from a Mac that went away.
    private static let heartbeat: Duration = .seconds(5 * 60)
    /// How often to look for an answer: at first, when one is likely, then backing off to protect battery.
    private static let lookDelays: (eager: Duration, patient: Duration, idle: Duration) = (
        .seconds(5), .seconds(30), .seconds(60)
    )
    private static let eagerLooks = 24
    private static let patientLooks = 44

    // MARK: - Variables

    private let cloud: AgentRunCloud
    private let bridge: OhmDeviceLinkBridge
    private let answer: (_ questionID: UUID, _ isAllowed: Bool) -> Void
    private var told: [AgentRun]?
    private var toldProgress: [AgentRun]?
    private var pendingProgress: [AgentRun]?
    private var lastSentAt: ContinuousClock.Instant?
    private var progressTask: Task<Void, Never>?
    private var latest: [AgentRun] = []
    private var beating: Task<Void, Never>?
    private var waiting: (runs: [AgentRun], rings: Set<String>)?
    private var sending: Task<Void, Never>?
    private var asked: Set<UUID> = []
    private var looking: Task<Void, Never>?

    // MARK: - Initializers

    /// Nil where this build may not use iCloud, or the launch keeps to itself.
    init?(bridge: OhmDeviceLinkBridge, answer: @escaping (_ questionID: UUID, _ isAllowed: Bool) -> Void) {
        guard !BrowserLaunchEnvironment.current.requiresIsolation, BrowserCloudSyncConfiguration.configured() != nil,
            let cloud = AgentRunCloud()
        else { return nil }
        self.cloud = cloud
        self.bridge = bridge
        self.answer = answer
    }

    isolated deinit {
        progressTask?.cancel()
        beating?.cancel()
        sending?.cancel()
        looking?.cancel()
    }

    // MARK: - Actions

    /// Tells the person's devices of `runs` immediately when they change state, question, or structure, and throttles
    /// live progress changes (`words`, `stepCount`) while an agent is running to once a minute. With iCloud
    /// turned off it takes back what it said, and says nothing more.
    func tell(_ runs: [AgentRun], rings: Set<String>, isOn: Bool) {
        guard isOn || told?.isEmpty == false else { return }
        guard bridge.pairedDevices.contains(where: { !$0.isMac }) else { return }
        latest = runs
        keepBeating(isOn && runs.contains(where: \.isOpen))
        let outline = runs.map { run -> AgentRun in
            var copy = run.outline
            if !copy.calls { copy.changedAt = .distantPast }
            return copy
        }
        if !rings.isEmpty || outline != told {
            cancelProgress()
            told = outline
            toldProgress = runs
            lastSentAt = .now
            enqueue(runs, rings: rings)
            return
        }
        guard isOn, hasRunningProgressChange(in: runs) else { return }
        let elapsed = lastSentAt.map { $0.duration(to: .now) } ?? Self.progressInterval
        if elapsed >= Self.progressInterval {
            cancelProgress()
            toldProgress = runs
            lastSentAt = .now
            enqueue(runs, rings: [])
            return
        }
        pendingProgress = runs
        guard progressTask == nil else { return }
        let delay = Self.progressInterval - elapsed
        progressTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, let latest = self.pendingProgress else { return }
            self.progressTask = nil
            self.pendingProgress = nil
            guard self.bridge.pairedDevices.contains(where: { !$0.isMac }) else { return }
            self.toldProgress = latest
            self.lastSentAt = .now
            self.enqueue(latest, rings: [])
        }
    }

    private func keepBeating(_ hasOpenRuns: Bool) {
        guard hasOpenRuns else {
            beating?.cancel()
            beating = nil
            return
        }
        guard beating == nil else { return }
        beating = Task { [weak self] in
            var wait = Self.heartbeat
            while (try? await Task.sleep(for: wait)) != nil {
                guard let self, !Task.isCancelled else { return }
                let quiet = lastSentAt.map { $0.duration(to: .now) } ?? Self.heartbeat
                wait = quiet >= Self.heartbeat ? Self.heartbeat : Self.heartbeat - quiet
                guard quiet >= Self.heartbeat, bridge.pairedDevices.contains(where: { !$0.isMac }) else { continue }
                cancelProgress()
                toldProgress = latest
                lastSentAt = .now
                enqueue(latest, rings: [])
            }
        }
    }

    private func hasRunningProgressChange(in runs: [AgentRun]) -> Bool {
        let previous = Dictionary(
            (toldProgress ?? []).map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        return runs.contains { run in
            guard run.state == .running else { return false }
            guard let before = previous[run.id] else { return true }
            return before.words != run.words || before.stepCount != run.stepCount
        }
    }

    private func cancelProgress() {
        progressTask?.cancel()
        progressTask = nil
        pendingProgress = nil
    }

    private func enqueue(_ runs: [AgentRun], rings: Set<String>) {
        waiting = (runs, rings.union(waiting?.rings ?? []))
        look(for: Set(runs.compactMap { $0.question?.takesYesOrNo == true ? $0.question?.id : nil }))
        guard sending == nil else { return }
        sending = Task {
            let mac = await bridge.identity()
            var failures = 0
            while let next = waiting {
                waiting = nil
                let runs = next.runs.map { run in
                    var run = run
                    (run.macID, run.macName) = (mac.deviceID, mac.name)
                    return run
                }
                do {
                    try await cloud.write(runs, of: mac.deviceID, rings: next.rings)
                    failures = 0
                } catch {
                    Self.logger.error("Couldn't write runs: \(error.localizedDescription, privacy: .public)")
                    let delay = Self.retryDelay * (1 << min(failures, 5))
                    failures += 1
                    do { try await Task.sleep(for: delay) } catch { break }
                    waiting = waiting.map { ($0.runs, $0.rings.union(next.rings)) } ?? next
                }
            }
            sending = nil
        }
    }

    /// Looks for answers to `questions` for as long as they wait.
    private func look(for questions: Set<UUID>) {
        guard questions != asked else { return }
        asked = questions
        looking?.cancel()
        looking = nil
        guard !questions.isEmpty else { return }
        looking = Task {
            for look in 0... {
                let delay: Duration =
                    look < Self.eagerLooks
                    ? Self.lookDelays.eager
                    : look < Self.patientLooks ? Self.lookDelays.patient : Self.lookDelays.idle
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled else { return }
                for given in (try? await cloud.takeAnswers(to: Array(questions))) ?? []
                where questions.contains(given.questionID) && bridge.hasSigned(given) {
                    answer(given.questionID, given.isAllowed)
                }
            }
        }
    }
}
