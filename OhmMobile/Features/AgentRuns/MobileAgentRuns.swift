import BackgroundTasks
import CloudKit
import OhmCore
import SwiftUI
import UserNotifications

/// Shows the runs on the person's Macs outside Ohm's own windows: in notifications, on its icon and in the Live
/// Activity. While Ohm is on screen they come from the Macs directly. Otherwise iCloud's pushes wake it, and they come
/// from there.
@MainActor
final class MobileAgentRuns {
    // MARK: - Types

    private struct ChatAction {
        let failureSuffix: String
        let lockedMessage: String
        let secretMessage: String
        let unhydratedMessage: String
        let unreachableMessage: String
        let needsTurns: (BrowserAskThread) -> Bool

        static var reply: ChatAction {
            ChatAction(
                failureSuffix: "replyFailed",
                lockedMessage: String(localized: "Unlock this Space in Ohm to continue."),
                secretMessage: String(localized: "Open Ohm on your Mac to enter the requested secret."),
                unhydratedMessage: String(localized: "Open Ohm to reply to this chat."),
                unreachableMessage: String(localized: "Couldn’t reach your Mac."),
                needsTurns: { !$0.hasTurns || $0.isCold })
        }

        static var stop: ChatAction {
            ChatAction(
                failureSuffix: "stopFailed",
                lockedMessage: String(localized: "Unlock this Space in Ohm to continue."),
                secretMessage: String(localized: "Open Ohm on your Mac to enter the requested secret."),
                unhydratedMessage: String(localized: "Open Ohm to stop this chat."),
                unreachableMessage: String(localized: "Couldn’t reach your Mac."),
                needsTurns: { $0.runningTurn == nil })
        }
    }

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
    private var hasSubscribed: Bool?
    private var subscriptionChange: Task<Void, Never>?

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
        return runs.map { answered.contains($0.deliveryID) ? $0.answered : $0 }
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
        OhmMobileDelegate.drainPendingActions(into: self)
    }

    // MARK: - Actions - Following

    func attachNotifications() {
        guard let ask, OhmAIFeatures.shared.isEnabled else { return }
        let bridge = ask.deviceLink.bridge
        bridge.localPresence = { [weak self] in
            let active = self?.isOnScreen == true
            return (active, active, active, 0)
        }
        bridge.receiveNotification = { [weak self] in await self?.receive($0) ?? false }
        bridge.dismissNotification = { await AgentNotice.dismiss($0) }
        ask.isPersonHere = isOnScreen
        bridge.publishPresence()
    }

    private func receive(_ run: AgentRun) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard OhmAIFeatures.shared.isEnabled, isOnScreen, let ask,
            [.authorized, .provisional].contains(settings.authorizationStatus)
        else { return false }
        if isShowing(run) || answered.contains(run.deliveryID) { return true }
        let chat = ask.chat(for: run.destination, allowingParent: false)
        let hidden = chat.map { isLocked($0, in: ask) || !ask.isVisible($0) } ?? true
        let content = UNMutableNotificationContent()
        AgentNotice.fill(content, with: hidden ? run.redacted : run, among: runs ?? [run])
        do {
            try await center.add(.init(identifier: run.deliveryID, content: content, trigger: nil))
            if isShowing(run) { await AgentNotice.dismiss(run) }
            return true
        } catch { return false }
    }

    /// Follows the Macs directly while Ohm is on screen, and leaves the rest to iCloud's pushes when it isn't.
    func setOnScreen(_ isOnScreen: Bool) {
        self.isOnScreen = isOnScreen
        following?.cancel()
        guard OhmAIFeatures.shared.isEnabled else {
            showing?.cancel()
            ask?.clearRequestedChat()
            cloudRuns = nil
            shown = nil
            setSubscribed(false)
            return
        }
        if isOnScreen { ohm.activateIfLinked() }
        attachNotifications()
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
                guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled else { return }
                let runs = withObservationTracking {
                    self.runs
                } onChange: {
                    continuation.yield()
                }
                if hasPairedMac { await askToNotify() }
                if let runs, runs != shown {
                    let due = bell.rings(for: runs).filter { run in
                        ask?.heardMacs.contains(run.macID) == true && ask?.routingHosts.contains(run.macID) == false
                    }
                    await show(runs, over: delivered, ringing: due)
                }
                // A reply being written changes many times a second, and the screen reads just as well at one.
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Reads what iCloud says now and brings everything on screen in line.
    func refresh() async {
        let backgroundTask = MobileBackgroundTask(named: "Refresh agent runs")
        defer { backgroundTask.end() }
        let delivered = await AgentNotice.delivered()
        guard OhmAIFeatures.shared.isEnabled, usesCloud(), let cloud, let runs = try? await cloud.runs(),
            OhmAIFeatures.shared.isEnabled
        else { return }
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

    /// Shows `runs` once whatever was shown before is, so two changes at once never start two activities. When `due`
    /// contains transitions detected over DeviceLink, delivers local notifications deduplicated by `run.deliveryID`.
    private func show(_ runs: [AgentRun], over delivered: [String: String?], ringing due: [AgentRun] = []) async {
        shown = runs
        let earlier = showing
        let next = Task {
            await earlier?.value
            guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled else { return }
            await AgentNotice.clear(delivered, except: runs)
            let alreadyShown = Set(delivered.values.compactMap { $0?.split(separator: "#").first.map(String.init) })
            let center = UNUserNotificationCenter.current()
            for run in due where !isShowing(run) && !alreadyShown.contains(run.deliveryID) {
                guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled else { return }
                let content = UNMutableNotificationContent()
                AgentNotice.fill(content, with: run, among: runs)
                try? await center.add(UNNotificationRequest(identifier: run.deliveryID, content: content, trigger: nil))
            }
            guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled else { return }
            await AgentActivity.show(runs, canStart: isOnScreen)
        }
        showing = next
        await next.value
    }

    /// Requests notification permission and subscribes to iCloud pushes whenever any paired Mac is linked.
    private func askToNotify() async {
        guard OhmAIFeatures.shared.isEnabled, hasPairedMac else { return }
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
        guard granted, OhmAIFeatures.shared.isEnabled, usesCloud() else { return }
        setSubscribed(true)
    }

    /// Serialize changes so a subscription already in flight cannot undo a later opt-out.
    private func setSubscribed(_ enabled: Bool) {
        guard let cloud else { return }
        let previous = subscriptionChange
        subscriptionChange = Task {
            await previous?.value
            guard hasSubscribed != enabled else { return }
            do {
                if enabled {
                    guard OhmAIFeatures.shared.isEnabled, usesCloud() else { return }
                    try await cloud.subscribe()
                } else {
                    let database = CKContainer(identifier: cloud.containerID).privateCloudDatabase
                    _ = try await database.deleteSubscription(withID: "AgentBells")
                }
                hasSubscribed = enabled
            } catch let error as CKError where !enabled && error.code == .unknownItem {
                hasSubscribed = false
            } catch {
                // Retry on the next scene change, including a launch while AI is still off.
                hasSubscribed = nil
            }
        }
    }

    // MARK: - Actions - Answers

    /// Whether the person has the run's chat in front of them here.
    func isShowing(_ run: AgentRun) -> Bool {
        guard isOnScreen, let ask, let chat = ask.chat(for: run.destination, allowingParent: false) else {
            return false
        }
        return ask.isViewedOnScreen(chat.id)
    }

    func open(_ target: AgentNotificationDestination) async {
        guard OhmAIFeatures.shared.isEnabled else { return }
        let ask = ohm.activate().ask
        ask.requestedChatID = nil
        ask.notificationDestination = target
        if ask.chat(for: target, allowingParent: false) == nil {
            await syncMissingChat(target.sessionID, on: target.hostDeviceID)
        }
    }

    /// A late sync must not dismiss a newer tap or reopen a chat after the person left.
    func syncMissingChat(_ chatID: UUID, on macID: UUID? = nil) async {
        guard OhmAIFeatures.shared.isEnabled else { return }
        let backgroundTask = MobileBackgroundTask(named: "Sync requested agent chat")
        defer { backgroundTask.end() }
        let ask = ohm.activate().ask
        let target = ask.notificationDestination
        await syncChat(chatID, on: macID, in: ask)
        guard OhmAIFeatures.shared.isEnabled, target == ask.notificationDestination else { return }
        if let target {
            guard target.sessionID == chatID, target.hostDeviceID == macID, ask.chat(for: target) == nil else { return }
        } else {
            guard ask.requestedChatID == chatID, ask.chat(of: chatID) == nil else { return }
        }
        ask.clearRequestedChat()
        BrowserNoticeCenter.shared.post(
            .failure(String(localized: "Couldn’t open this chat. Check your Mac and try again.")))
    }

    /// Gives the person's answer to the run's Mac, by iCloud when it can't be reached. One neither can take is said.
    func answer(_ run: AgentRun, isAllowed: Bool) async {
        guard OhmAIFeatures.shared.isEnabled else { return }
        guard let question = run.question, question.takesYesOrNo, !AgentNotice.isRedacted(run) else { return }
        if let ask, let chat = ask.chat(for: run.destination, allowingParent: false),
            isLocked(chat, in: ask) || !ask.isVisible(chat)
        {
            return
        }
        let backgroundTask = MobileBackgroundTask(named: "Answer agent question")
        defer { backgroundTask.end() }
        let bridge = ohm.activate().deviceLink.bridge
        var isDelivered = await ohm.activate().ask.answer(question.id, isAllowed: isAllowed, on: run.macID)
        if !isDelivered, usesCloud(), let cloud, let answer = await bridge.sign(question.id, isAllowed: isAllowed) {
            isDelivered = (try? await cloud.send(answer)) != nil
        }
        if isDelivered {
            answered.insert(run.deliveryID)
            return await refresh()
        }
        await notifyFailure(
            for: run,
            identifier: "\(run.deliveryID)/answerFailed",
            body: String(localized: "\(macLabel(for: run)) didn’t get your answer. Open Ohm to try again."))
    }

    /// Sends a quick reply or follow-up message from a notification directly to the run's chat on its Mac.
    func sendReply(_ text: String, to run: AgentRun) async {
        guard OhmAIFeatures.shared.isEnabled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let backgroundTask = MobileBackgroundTask(named: "Send agent reply")
        defer { backgroundTask.end() }
        let ask = ohm.activate().ask
        let action = ChatAction.reply
        let failureID = "\(run.deliveryID)/\(action.failureSuffix)"
        guard let chat = await prepareChat(for: run, in: ask, action: action) else { return }
        let previousTurnID = chat.turns.last?.id
        ask.send(trimmed, in: chat.id)
        guard let sentTurn = ask.threadMetadata(chat.id)?.turns.last, sentTurn.id != previousTurnID else {
            await notifyFailure(
                for: run,
                identifier: failureID,
                body: String(localized: "\(macLabel(for: run)) didn’t get your reply. Open Ohm to try again."))
            return
        }
        // Wait briefly so immediate dispatch failures surface instead of marking a dropped reply delivered.
        for _ in 0..<25 {
            guard let state = ask.threadMetadata(chat.id)?.turns.first(where: { $0.id == sentTurn.id })?.state else {
                break
            }
            if state != .running {
                if state.failureMessage != nil || state == .stopped {
                    await notifyFailure(
                        for: run,
                        identifier: failureID,
                        body: String(localized: "\(macLabel(for: run)) didn’t get your reply. Open Ohm to try again."))
                    return
                }
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        answered.insert(run.deliveryID)
        await refresh()
    }

    /// Stops a running chat on its Mac from the Live Activity.
    func stop(_ run: AgentRun) async {
        guard OhmAIFeatures.shared.isEnabled else { return }
        let backgroundTask = MobileBackgroundTask(named: "Stop agent run")
        defer { backgroundTask.end() }
        let ask = ohm.activate().ask
        guard let chat = await prepareChat(for: run, in: ask, action: .stop) else { return }
        ask.stop(chat.id, turn: run.turnID)
        await refresh()
    }

    private func prepareChat(
        for run: AgentRun, in ask: AskSessionStore, action: ChatAction
    ) async -> BrowserAskThread? {
        let failureID = "\(run.deliveryID)/\(action.failureSuffix)"
        var chat = ask.chat(for: run.destination, allowingParent: false)
        if chat == nil {
            await syncChat(run.id, on: run.macID, in: ask)
            chat = ask.chat(for: run.destination, allowingParent: false)
        }
        guard let initial = chat else {
            await notifyFailure(for: run, identifier: failureID, body: action.unreachableMessage)
            return nil
        }
        if let reason = blockedReason(for: initial, in: ask, action: action) {
            await notifyFailure(for: run, identifier: failureID, body: reason)
            return nil
        }
        if initial.isCold { ask.hydrateInPlace(initial.id) }
        if let current = ask.threadMetadata(initial.id), action.needsTurns(current) {
            await ask.loadTurns(of: current.id)
        }
        guard let hydrated = ask.threadMetadata(initial.id), !hydrated.isCold else {
            await notifyFailure(for: run, identifier: failureID, body: action.unhydratedMessage)
            return nil
        }
        if let reason = blockedReason(for: hydrated, in: ask, action: action) {
            await notifyFailure(for: run, identifier: failureID, body: reason)
            return nil
        }
        return hydrated
    }

    private func syncChat(_ chatID: UUID, on macID: UUID?, in ask: AskSessionStore) async {
        if let macID, macID != UUID(uuid: UUID_NULL) {
            await ask.syncChats(with: macID)
            return
        }
        for mac in ask.deviceLink.pairedMacs {
            await ask.syncChats(with: mac.id)
            if ask.chat(of: chatID) != nil { return }
        }
    }

    private func blockedReason(for chat: BrowserAskThread, in ask: AskSessionStore, action: ChatAction) -> String? {
        if isLocked(chat, in: ask) || !ask.isVisible(chat) { return action.lockedMessage }
        if chat.hasPendingSecretPrompt { return action.secretMessage }
        return nil
    }

    private func isLocked(_ chat: BrowserAskThread, in ask: AskSessionStore) -> Bool {
        let lookup = ask.spaceIDForTab ?? { _ in nil }
        let spaces = chat.touchedSpaceIDs(spaceIDForTab: lookup).union([ask.spaceID(of: chat)])
        return chat.takesUnlocking || spaces.contains { $0.map(requiresUnlocking) ?? false }
    }

    private func macLabel(for run: AgentRun) -> String {
        run.macName.isEmpty ? String(localized: "Your Mac") : run.macName
    }

    private func notifyFailure(for run: AgentRun, identifier: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.userInfo[AgentNotificationDestination.key] = run.destination.encoded
        content.title = String(localized: "Ohm")
        content.body = body
        content.sound = .default
        let requestID =
            identifier.hasPrefix(AgentNotice.failurePrefix) ? identifier : "\(AgentNotice.failurePrefix)\(identifier)"
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: requestID, content: content, trigger: nil))
    }

    // MARK: - Mutators

    private func linkedRuns(of mac: BrowserLinkedDevice, in ask: AskSessionStore) -> [AgentRun] {
        ask.threads.filter { $0.hostDeviceID == mac.id }.compactMap { chat in
            var run = AgentRun(
                chat,
                isHidden: isLocked(chat, in: ask),
                isWatched: ask.isViewedOnScreen(chat.id),
                lifecycleState: ask.effectiveLifecycleState(of: chat))
            run?.macID = mac.id
            run?.macName = mac.name
            return run
        }
    }
}
