import BackgroundTasks
import OhmCore
import SwiftUI
import UserNotifications

/// Shows the runs on the person's Macs outside Ohm's own windows: in notifications, on its icon and in the Live
/// Activity. While Ohm is on screen they come from the Macs directly. Otherwise iCloud's pushes wake it, and they come
/// from there.
@MainActor
final class MobileAgentRuns {
    // MARK: - Static Variables

    /// The one the app delegate reaches, since iOS makes the delegate before the app.
    static weak var current: MobileAgentRuns?
    static let refreshTask = "app.ohm.browser.agents"

    // MARK: - Variables

    private let ohm: OhmIntelligenceHost
    private let requiresUnlocking: (UUID) -> Bool
    /// Whether the person has Ohm use iCloud.
    private let usesCloud: () -> Bool
    /// Nil where the launch keeps to itself, or the build may not use iCloud, which leaves the Macs in reach.
    private let cloud: AgentRunCloud?
    /// What iCloud last said, which stands in for a Mac that can't be reached. Nil until it said anything.
    private var cloudRuns: [AgentRun]?
    /// The questions answered here, which their Macs may not have said yet.
    private var answered: Set<String> = []
    /// Tracks runs seen over DeviceLink so transitions fire local notifications even without an iCloud push.
    private var bell = AgentBell()
    private var isOnScreen = false
    private var following: Task<Void, Never>?
    private var showing: Task<Void, Never>?
    /// The runs on screen now, in whichever of its places.
    private var shown: [AgentRun]?
    private var hasAskedPermission = false
    private var hasSubscribed = false

    private var ask: AskSessionStore? { ohm.intelligence?.ask }
    private var hasPairedMac: Bool {
        ohm.intelligence?.deviceLink.pairedMacs.isEmpty == false || OhmDeviceLinkBridge.hasDevices
    }

    /// Every linked Mac's runs as this device knows them best, or nil while it has yet to hear of one's. Until then
    /// what is on screen stays, since not knowing of a run isn't its end.
    private var runs: [AgentRun]? {
        guard let ask, let macs = ohm.intelligence?.deviceLink.pairedMacs else {
            return OhmDeviceLinkBridge.hasDevices ? nil : []
        }
        var runs: [AgentRun] = []
        for mac in macs {
            let told = cloudRuns?.filter { $0.macID == mac.id }
            if isOnScreen, mac.isReachable ? ask.heardMacs.contains(mac.id) : told?.isEmpty != false {
                runs += linkedRuns(of: mac, in: ask)
            } else if let told {
                runs += told
            } else {
                return nil
            }
        }
        return runs.map { answered.contains($0.callID) ? $0.answered : $0 }
    }

    // MARK: - Initializers

    init(
        ohm: OhmIntelligenceHost, isIsolated: Bool, usesCloud: @escaping () -> Bool,
        requiresUnlocking: @escaping (UUID) -> Bool
    ) {
        self.ohm = ohm
        self.usesCloud = usesCloud
        self.requiresUnlocking = requiresUnlocking
        let configuration = isIsolated ? nil : BrowserCloudSyncConfiguration.configured()
        cloud = configuration.flatMap {
            CloudKitBrowserCloudSyncRemoteService.currentProcessContainsContainer($0.containerIdentifier)
                ? AgentRunCloud() : nil
        }
        Self.current = self
        AgentAnswerIntent.answer = { [weak self] run, isAllowed in await self?.answer(run, isAllowed: isAllowed) }
        AgentStopIntent.stop = { [weak self] run in await self?.stop(run) }
    }

    // MARK: - Actions - Following

    /// Follows the Macs directly while Ohm is on screen, and leaves the rest to iCloud's pushes when it isn't.
    func setOnScreen(_ isOnScreen: Bool) {
        self.isOnScreen = isOnScreen
        following?.cancel()
        guard isOnScreen else {
            ohm.intelligence?.deviceLink.bridge.doubtLinks()
            ask?.heardMacs = []
            return lookAgainLater()
        }
        following = Task {
            Task {
                await askToNotify()
                await refresh()
            }
            let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            continuation.yield()
            for await _ in changes {
                let delivered = await AgentNotice.delivered()
                // What it would see once Ohm left the screen isn't what the Macs say.
                guard !Task.isCancelled else { return }
                let runs = withObservationTracking {
                    self.runs
                } onChange: {
                    continuation.yield()
                }
                if hasPairedMac { await askToNotify() }
                if let runs, runs != shown {
                    let due = bell.rings(for: runs)
                    await show(runs, over: delivered, ringing: due)
                }
                // A reply being written changes many times a second, and the screen reads just as well at one.
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Reads what iCloud says now and brings everything on screen in line.
    func refresh() async {
        let delivered = await AgentNotice.delivered()
        guard usesCloud(), let cloud, let runs = try? await cloud.runs() else { return }
        ohm.activateIfLinked()
        cloudRuns = runs
        if let runs = self.runs { await show(runs, over: delivered) }
        if !isOnScreen { lookAgainLater() }
    }

    /// Has iOS open Ohm in the background when it sees fit, for a push it held back, while an agent is at work.
    private func lookAgainLater() {
        guard cloud != nil, shown?.contains(where: { !$0.calls }) == true else { return }
        try? BGTaskScheduler.shared.submit(BGAppRefreshTaskRequest(identifier: Self.refreshTask))
    }

    /// The run that needs the person most, once iCloud said what there is.
    func lead() async -> AgentRun? {
        await refresh()
        return AgentRun.lead(of: runs?.filter(\.calls) ?? [])
    }

    /// Shows `runs` once whatever was shown before is, so two changes at once never start two activities. When `due`
    /// contains transitions detected over DeviceLink, delivers local notifications deduplicated by `run.callID`.
    private func show(_ runs: [AgentRun], over delivered: [String: String?], ringing due: [AgentRun] = []) async {
        shown = runs
        let earlier = showing
        let next = Task {
            await earlier?.value
            await AgentNotice.clear(delivered, except: runs)
            let alreadyShown = Set(delivered.values.compactMap { $0?.split(separator: "#").first.map(String.init) })
            let center = UNUserNotificationCenter.current()
            for run in due where !isShowing(run) && !alreadyShown.contains(run.callID) {
                let content = UNMutableNotificationContent()
                AgentNotice.fill(content, with: run, among: runs)
                try? await center.add(UNNotificationRequest(identifier: run.callID, content: content, trigger: nil))
            }
            await AgentActivity.show(runs, canStart: isOnScreen)
        }
        showing = next
        await next.value
    }

    /// Requests notification permission and subscribes to iCloud pushes whenever any paired Mac is linked.
    private func askToNotify() async {
        guard hasPairedMac else { return }
        let granted: Bool
        if hasAskedPermission {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            granted = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        } else {
            hasAskedPermission = true
            granted =
                (try? await UNUserNotificationCenter.current().requestAuthorization(options: [
                    .alert, .sound, .badge,
                ])) == true
        }
        guard granted, !hasSubscribed, usesCloud(), let cloud else { return }
        hasSubscribed = (try? await cloud.subscribe()) != nil
    }

    // MARK: - Actions - Answers

    /// Whether the person has the run's chat in front of them here.
    func isShowing(_ run: AgentRun) -> Bool {
        guard isOnScreen, let ask, let chat = ask.chat(of: run.id) else { return false }
        return ask.isViewedOnScreen(chat.id)
    }

    /// Gives the person's answer to the run's Mac, by iCloud when it can't be reached. One neither can take is said.
    func answer(_ run: AgentRun, isAllowed: Bool) async {
        guard let question = run.question, question.takesYesOrNo else { return }
        let bridge = ohm.activate().deviceLink.bridge
        var isDelivered = await ohm.activate().ask.answer(question.id, isAllowed: isAllowed, on: run.macID)
        if !isDelivered, usesCloud(), let cloud, let answer = await bridge.sign(question.id, isAllowed: isAllowed) {
            isDelivered = (try? await cloud.send(answer)) != nil
        }
        if isDelivered {
            answered.insert(run.callID)
            return await refresh()
        }
        let content = UNMutableNotificationContent()
        content.title = run.title.isEmpty ? String(localized: "Ask") : run.title
        content.body = String(localized: "\(run.macName) didn’t get your answer. Open Ohm to try again.")
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: run.callID, content: content, trigger: nil))
    }

    /// Sends a quick reply or follow-up message from a notification directly to the run's chat on its Mac.
    func sendReply(_ text: String, to run: AgentRun) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let ask = ohm.activate().ask
        var chat = ask.chat(of: run.id)
        if chat == nil {
            await ask.syncChats(with: run.macID)
            chat = ask.chat(of: run.id)
        }
        guard let chat else {
            let content = UNMutableNotificationContent()
            content.title = run.title.isEmpty ? String(localized: "Ask") : run.title
            content.body = String(localized: "\(run.macName) couldn’t be reached. Open Ohm to reply.")
            content.sound = .default
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "\(run.callID)/replyFailed", content: content, trigger: nil))
            return
        }
        ask.send(trimmed, in: chat.id)
        answered.insert(run.callID)
        await refresh()
    }

    /// Stops a running chat on its Mac from the Live Activity.
    func stop(_ run: AgentRun) async {
        let ask = ohm.activate().ask
        var chat = ask.chat(of: run.id)
        if chat == nil {
            await ask.syncChats(with: run.macID)
            chat = ask.chat(of: run.id)
        }
        guard let chat else { return }
        if chat.runningTurn == nil { await ask.loadTurns(of: chat.id) }
        ask.stop(chat.id, turn: run.turnID)
        await refresh()
    }

    // MARK: - Mutators

    private func linkedRuns(of mac: BrowserLinkedDevice, in ask: AskSessionStore) -> [AgentRun] {
        ask.threads.filter { $0.hostDeviceID == mac.id }.compactMap { chat in
            var run = AgentRun(
                chat,
                isHidden: chat.takesUnlocking
                    || chat.touchedSpaceIDs(spaceIDForTab: ask.spaceIDForTab ?? { _ in nil })
                        .contains { $0.map(requiresUnlocking) ?? false },
                isWatched: ask.isViewedOnScreen(chat.id))
            run?.macID = mac.id
            run?.macName = mac.name
            return run
        }
    }
}
