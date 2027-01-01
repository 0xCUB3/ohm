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

    /// A direct message from a Mac takes precedence until iCloud catches up.
    struct Notices {
        private(set) var cloud: [AgentRunReport] = []
        private(set) var dismissed: [String: Date] = [:]

        mutating func dismiss(_ run: AgentRun, at date: Date = .now) {
            dismissed[run.deliveryID] = date
        }

        /// Retain a dismissal across a brief disconnect, and as long as a stale copy could restore the call.
        mutating func forgetEndedCalls(in news: News, at date: Date = .now) {
            guard !dismissed.isEmpty else { return }
            let known = Set((news.reports + cloud).flatMap(\.runs).map(\.deliveryID))
            dismissed = dismissed.filter {
                known.contains($0.key) || date.timeIntervalSince($0.value) < AgentRun.outcomeLife
            }
        }

        mutating func receive(_ run: AgentRun) {
            dismissed[run.deliveryID] = nil
            guard let host = cloud.firstIndex(where: { $0.macID == run.macID }),
                let index = cloud[host].runs.firstIndex(where: { $0.deliveryID == run.deliveryID })
            else { return }
            cloud[host].runs[index].isWatched = false
            cloud[host].runs[index].isSeen = nil
        }

        mutating func refresh(_ reports: [AgentRunReport]) {
            cloud = reports.map { report in
                guard let written = report.writtenAt else { return report }
                // Repeated or out-of-order fetches must preserve a subsequent Device Link notification.
                if written != .distantPast, let previous = cloud.first(where: { $0.macID == report.macID }),
                    let last = previous.writtenAt, last >= written
                {
                    return previous
                }
                for run in report.runs where run.calls && !run.isWatched {
                    if let date = dismissed[run.deliveryID], written > date { dismissed[run.deliveryID] = nil }
                }
                return report
            }
        }
    }

    /// What the linked Macs last said, each for itself.
    struct News: Equatable {
        let reports: [AgentRunReport]
        /// The linked Macs, or nil while that can't be told.
        let macs: Set<UUID>?
        /// A live link supersedes iCloud for its Mac. Missing chats in a local cache prove nothing.
        let noticeReports: [AgentRunReport]
        let readHere: Set<String>

        var runs: [AgentRun] { noticeReports.flatMap(\.runs) }

        init(reports: [AgentRunReport], macs: Set<UUID>?, cloud: [AgentRunReport], dismissed: Set<String> = []) {
            self.reports = reports
            self.macs = macs
            let cloud = cloud.filter { macs?.contains($0.macID) != false }
            let cached = reports.filter { $0.writtenAt == .distantPast }
            readHere = Set(cached.flatMap(\.runs).filter { $0.isWatched || $0.isSeen == true }.map(\.deliveryID))
            let live = reports.filter { $0.writtenAt == nil }
            let heard = Set(live.map(\.macID))
            // The linked chat list can lag a dismissal and doesn't carry another device's viewing state.
            // Suppress only that call so a new question in the same chat can still ring.
            let quiet = dismissed.union(
                cloud.flatMap(\.runs).filter { $0.isWatched || $0.isSeen == true }.map(\.deliveryID))
            noticeReports = (live + cloud.filter { !heard.contains($0.macID) }).map { report in
                var report = report
                for index in report.runs.indices where quiet.contains(report.runs[index].deliveryID) {
                    report.runs[index].isWatched = true
                }
                return report
            }
        }
    }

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
    fileprivate static var missingRunNotice: BrowserNotice {
        .failure(String(localized: "Couldn’t open this chat. Check your Mac and try again."))
    }

    // MARK: - Variables

    private let ohm: OhmIntelligenceHost
    private let requiresUnlocking: (UUID) -> Bool
    /// Whether the person has Ohm use iCloud.
    private let usesCloud: () -> Bool
    /// Nil where the launch keeps to itself, or the build may not use iCloud, which leaves the Macs in reach.
    private let cloud: AgentRunCloud?
    /// What iCloud last said, which stands in for a Mac that can't be reached.
    private var notices = Notices()
    private let activity = AgentActivityPresenter()
    private let activityPreferences = AgentActivityPreferences.shared
    /// Chat IDs started or opened on this device (most recent last, capped) for the `thisDevice` Live Activity trigger.
    private var engagedChatIDs: [UUID] = []
    private static let engagedChatLimit = 200
    /// What was answered and stopped here, which its Mac may not have said yet.
    private var replies = AgentRunReplies()
    /// Tracks runs seen over DeviceLink so transitions fire local notifications even without an iCloud push.
    private var bell = AgentBell()
    private var isOnScreen = false
    /// The windows in front that say themselves what a run asks.
    private var askingWindows: Set<UUID> = []
    private var following: Task<Void, Never>?
    private var showing: Task<Void, Never>?
    /// What is on screen now, in whichever of its places.
    private var shown: News?
    /// Looks at the Live Activity again though nothing changed.
    private var lookingAgain: Task<Void, Never>?
    private var hasAskedPermission = false
    private var hasSubscribed: Bool?
    private var subscriptionChange: Task<Void, Never>?

    private var ask: AskSessionStore? { ohm.intelligence?.ask }
    /// iOS lets only an app in the foreground start one, which it still is on its way off screen.
    private var canStartActivity: Bool { UIApplication.shared.applicationState != .background }
    private var hasPairedMac: Bool {
        ohm.intelligence?.deviceLink.pairedMacs.isEmpty == false || OhmDeviceLinkBridge.hasDevices
    }

    /// Every linked Mac's runs as this device knows them best. A Mac it knows nothing of isn't among the reports.
    private var news: News {
        let dismissed = Set(notices.dismissed.keys)
        let cloud = notices.cloud.map { report in
            var report = report
            report.runs = report.runs.map(replies.applied(to:))
            return report
        }
        guard let ask, let macs = ohm.intelligence?.deviceLink.pairedMacs, !macs.isEmpty else {
            return News(
                reports: [], macs: OhmDeviceLinkBridge.pairedMacIDs, cloud: cloud, dismissed: dismissed)
        }
        let reports = macs.compactMap { mac -> AgentRunReport? in
            let told = cloud.first { $0.macID == mac.id }
            let live = mac.isReachable && ask.heardMacs.contains(mac.id)
            guard isOnScreen, live || told?.runs.isEmpty != false else { return told }
            return AgentRunReport(
                macID: mac.id, runs: linkedRuns(of: mac, in: ask).map(replies.applied(to:)),
                writtenAt: live ? nil : .distantPast)
        }
        return News(reports: reports, macs: Set(macs.map(\.id)), cloud: cloud, dismissed: dismissed)
    }

    // MARK: - Initializers

    init(
        ohm: OhmIntelligenceHost, isIsolated: Bool, usesCloud: @escaping () -> Bool,
        requiresUnlocking: @escaping (UUID) -> Bool
    ) {
        self.ohm = ohm
        self.usesCloud = usesCloud
        self.requiresUnlocking = requiresUnlocking
        cloud = isIsolated ? nil : Self.configuredCloud()
        Self.current = self
        engagedChatIDs = (UserDefaults.standard.stringArray(forKey: AgentActivitySettings.engagedChatsKey) ?? [])
            .compactMap(UUID.init(uuidString:))
        activityPreferences.onChange = { [weak self] _ in
            guard let self else { return }
            Task {
                let delivered = await AgentNotice.delivered()
                await self.show(self.news, over: delivered)
            }
        }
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
        bridge.dismissNotification = { [weak self] run in
            self?.notices.dismiss(run)
            await AgentNotice.dismiss(run, among: self?.news.runs ?? [])
        }
        ask.isPersonHere = isOnScreen
        bridge.publishPresence()
    }

    private func receive(_ run: AgentRun) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard OhmAIFeatures.shared.isEnabled, isOnScreen, let ask,
            [.authorized, .provisional].contains(settings.authorizationStatus)
        else { return false }
        if isShowing(run) || replies.hasAnswered(run) { return true }
        notices.receive(run)
        let chat = ask.chat(for: run.destination, allowingParent: false)
        let hidden = chat.map { isLocked($0, in: ask) || !ask.isVisible($0) } ?? true
        let content = UNMutableNotificationContent()
        AgentNotice.fill(
            content, with: hidden ? run.redacted : run, among: news.runs,
            settings: activityPreferences.settings, clankerMode: AgentTerminology.shared.clankerMode)
        do {
            try await center.add(.init(identifier: run.deliveryID, content: content, trigger: nil))
            if isShowing(run) { await AgentNotice.dismiss(run, among: news.runs) }
            return true
        } catch { return false }
    }

    /// Follows the Macs directly while Ohm is on screen, and leaves the rest to iCloud's pushes when it isn't.
    func setOnScreen(_ isOnScreen: Bool) {
        let last = self.isOnScreen && !isOnScreen ? news : nil
        self.isOnScreen = isOnScreen
        following?.cancel()
        guard OhmAIFeatures.shared.isEnabled else {
            showing?.cancel()
            ask?.clearRequestedChat()
            lookingAgain?.cancel()
            notices = Notices()
            shown = nil
            setSubscribed(false)
            Task { await activity.clear() }
            return
        }
        if isOnScreen { ohm.activateIfLinked() }
        attachNotifications()
        guard isOnScreen else {
            ohm.intelligence?.deviceLink.bridge.doubtLinks()
            ask?.heardMacs = []
            // The last chance to start an activity for a run that began just now.
            if let last, canStartActivity { Task { await show(last) } }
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
                let news = withObservationTracking {
                    self.news
                } onChange: {
                    continuation.yield()
                }
                if hasPairedMac { await askToNotify() }
                if let ask { recordEngaged(in: ask) }
                if news != shown {
                    // Only a live chat list can ring for a Mac without notification routing.
                    let live = news.noticeReports.filter { $0.writtenAt == nil }
                    let due = bell.rings(
                        for: live.flatMap(\.runs), reporting: Set(live.map(\.macID)), linked: news.macs
                    ).filter { ask?.routingHosts.contains($0.macID) == false }
                    await show(news, over: delivered, ringing: due)
                }
                // A reply being written changes many times a second, and the screen reads just as well at one.
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private static func configuredCloud() -> AgentRunCloud? {
        guard let configuration = BrowserCloudSyncConfiguration.configured(),
            CloudKitBrowserCloudSyncRemoteService.currentProcessContainsContainer(configuration.containerIdentifier)
        else { return nil }
        return AgentRunCloud()
    }

    /// A quiet push can wake the process before SwiftUI creates the application and its linked devices.
    static func refreshInBackground() async -> UIBackgroundFetchResult {
        if let current {
            await current.refresh()
            return .newData
        }
        let launch = BrowserLaunchEnvironment.current
        guard !launch.requiresIsolation, OhmAIFeatures.shared.isEnabled,
            let choice = launch.deviceDefaults.string(forKey: BrowserSync.choiceKey).flatMap(BrowserSyncChoice.init),
            choice.usesICloud, let cloud = configuredCloud()
        else { return .noData }
        let task = MobileBackgroundTask(named: "Refresh agent notifications")
        defer { task.end() }
        let delivered = await AgentNotice.delivered()
        guard let reports = try? await cloud.reports() else { return .failed }
        guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled, current?.usesCloud() != false else { return .noData }
        await AgentNotice.clear(delivered, from: reports, macs: OhmDeviceLinkBridge.pairedMacIDs, settings: .load())
        return reports.isEmpty ? .noData : .newData
    }

    /// Reads what iCloud says now, when it can, and brings everything on screen in line.
    func refresh() async {
        let backgroundTask = MobileBackgroundTask(named: "Refresh agent runs")
        defer { backgroundTask.end() }
        let delivered = await AgentNotice.delivered()
        guard OhmAIFeatures.shared.isEnabled else { return }
        let reports = usesCloud() ? try? await cloud?.reports() : []
        guard OhmAIFeatures.shared.isEnabled else { return }
        if let reports { notices.refresh(reports) }
        ohm.activateIfLinked()
        // Without word from iCloud, a notification that came since would pass for an old one.
        await show(news, over: reports != nil ? delivered : nil)
        if !isOnScreen { lookAgainLater() }
    }

    /// Has iOS open Ohm in the background when it sees fit, for a push it held back, while an agent is at work.
    private func lookAgainLater() {
        guard cloud != nil, activity.hasOpenRuns else { return }
        try? BGTaskScheduler.shared.submit(BGAppRefreshTaskRequest(identifier: Self.refreshTask))
    }

    /// Looks at the Live Activity again at `date`, reading iCloud anew when that is where the runs come from.
    private func lookAgain(at date: Date?) {
        lookingAgain?.cancel()
        lookingAgain = nil
        guard let date else { return }
        let wait = max(0, date.timeIntervalSinceNow)
        // iOS gives an app off screen half a minute at most.
        guard isOnScreen || wait <= AgentRunLedger.settling else { return }
        lookingAgain = Task {
            let backgroundTask = MobileBackgroundTask(named: "Settle agent activity")
            defer { backgroundTask.end() }
            guard (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
            if isOnScreen { await show(news) } else { await refresh() }
        }
    }

    /// Shows `news` once whatever was shown before is, so two changes at once never start two activities. When `due`
    /// contains transitions detected over DeviceLink, delivers local notifications deduplicated by `run.deliveryID`.
    /// Without `delivered` it leaves the notifications alone and sees to the Live Activity only.
    private func show(_ news: News, over delivered: [AgentNotice]? = nil, ringing due: [AgentRun] = []) async {
        let backgroundTask = MobileBackgroundTask(named: "Show agent runs")
        defer { backgroundTask.end() }
        if delivered != nil {
            if let macs = news.macs, shown?.macs != macs, !BrowserLaunchEnvironment.current.requiresIsolation {
                AgentActivitySettings.shareMacIDs(macs)
            }
            notices.forgetEndedCalls(in: news)
            shown = news
        }
        let earlier = showing
        let next = Task {
            await earlier?.value
            guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled else { return }
            let settings = activityPreferences.settings
            if let delivered {
                await AgentNotice.clear(
                    delivered, from: news.noticeReports, macs: news.macs, readHere: news.readHere, settings: settings)
                await ring(due, among: news.runs, over: delivered)
            }
            guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled else { return }
            let nextLook = await activity.present(
                news.reports, from: news.macs, replies: replies, canStart: canStartActivity,
                engagedChatIDs: Set(engagedChatIDs), isRead: isShowing)
            lookAgain(at: nextLook)
        }
        showing = next
        await next.value
    }

    private func ring(_ due: [AgentRun], among runs: [AgentRun], over delivered: [AgentNotice]) async {
        let alreadyShown = Set(delivered.compactMap(\.deliveryID))
        let center = UNUserNotificationCenter.current()
        for run in due where !isShowing(run) && !alreadyShown.contains(run.deliveryID) {
            guard !Task.isCancelled, OhmAIFeatures.shared.isEnabled else { return }
            let content = UNMutableNotificationContent()
            AgentNotice.fill(
                content, with: run, among: runs, settings: activityPreferences.settings,
                clankerMode: AgentTerminology.shared.clankerMode)
            try? await center.add(UNNotificationRequest(identifier: run.deliveryID, content: content, trigger: nil))
        }
    }

    /// Subscribes to iCloud pushes and requests notification permission whenever any paired Mac is linked.
    private func askToNotify() async {
        guard OhmAIFeatures.shared.isEnabled, hasPairedMac else { return }
        // The quiet pushes that keep the Live Activity going need no permission, so a refusal doesn't end them.
        if usesCloud() { setSubscribed(true) }
        guard !hasAskedPermission else { return }
        hasAskedPermission = true
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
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

    /// Whether a window asks what the run asks, in its lip or banner, so that iOS needn't as well.
    func isAsking(_ run: AgentRun) -> Bool {
        guard isOnScreen, !askingWindows.isEmpty, let question = run.question, let ask,
            let chat = ask.chat(for: run.destination, allowingParent: false), let approval = chat.pendingApproval
        else { return false }
        return approval.id == question.id && VersoRequest(approval, of: chat.id, in: ask) != nil
    }

    func setAsks(_ asks: Bool, in windowID: UUID) {
        if asks { askingWindows.insert(windowID) } else { askingWindows.remove(windowID) }
    }

    func open(_ target: AgentNotificationDestination) async {
        guard OhmAIFeatures.shared.isEnabled else { return }
        markEngaged(target.sessionID)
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
        guard OhmAIFeatures.shared.isEnabled, target == ask.notificationDestination, ask.requestedRun == nil else {
            return
        }
        if let target {
            guard target.sessionID == chatID, target.hostDeviceID == macID else { return }
            // A subagent that never came is seen to in the run that gave it its work.
            if let parent = target.parentSessionID, ask.chat(for: target) != nil {
                ask.notificationDestination = .init(hostDeviceID: target.hostDeviceID, sessionID: parent)
                return
            }
        } else {
            guard ask.requestedChatID == chatID else { return }
        }
        ask.clearRequestedChat()
        BrowserNoticeCenter.shared.post(Self.missingRunNotice)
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
            replies.answer(run)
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
        replies.answer(run)
        await refresh()
    }

    /// Stops a running chat on its Mac from the Live Activity.
    func stop(_ run: AgentRun) async {
        guard OhmAIFeatures.shared.isEnabled else { return }
        let backgroundTask = MobileBackgroundTask(named: "Stop agent run")
        defer { backgroundTask.end() }
        let ask = ohm.activate().ask
        let action = ChatAction.stop
        guard let chat = await prepareChat(for: run, in: ask, action: action) else { return }
        // The card may only say so once the Mac did it.
        let isStopped = try? await ask.deviceLink.bridge.call(run.macID) {
            try await $0.stopChatSession(run.id, turnID: run.turnID.uuidString)
        }
        guard isStopped == true else {
            return await notifyFailure(
                for: run, identifier: "\(run.deliveryID)/\(action.failureSuffix)",
                body: isStopped == nil ? action.unreachableMessage : action.unhydratedMessage)
        }
        ask.stop(chat.id, turn: run.turnID)
        replies.stop(run)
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

    /// Records a chat as started or opened on this device for the `thisDevice` Live Activity trigger.
    func markEngaged(_ id: UUID) {
        if let index = engagedChatIDs.firstIndex(of: id) {
            engagedChatIDs.remove(at: index)
        }
        engagedChatIDs.append(id)
        if engagedChatIDs.count > Self.engagedChatLimit {
            engagedChatIDs.removeFirst(engagedChatIDs.count - Self.engagedChatLimit)
        }
        UserDefaults.standard.set(engagedChatIDs.map(\.uuidString), forKey: AgentActivitySettings.engagedChatsKey)
    }

    private func recordEngaged(in ask: AskSessionStore) {
        for chat in ask.threads where ask.isViewedOnScreen(chat.id) {
            if !engagedChatIDs.contains(chat.id) { markEngaged(chat.id) }
            if let remoteID = chat.remoteSessionID, !engagedChatIDs.contains(remoteID) { markEngaged(remoteID) }
        }
    }

    private func linkedRuns(of mac: BrowserLinkedDevice, in ask: AskSessionStore) -> [AgentRun] {
        ask.threads.filter { $0.hostDeviceID == mac.id }.compactMap { chat in
            var run = AgentRun(chat, in: ask, isHidden: isLocked(chat, in: ask))
            // Opening a chat already seen elsewhere is news as well, since it takes its card away.
            run?.isWatched = ask.isViewedOnScreen(chat.id)
            run?.macID = mac.id
            run?.macName = mac.name
            return run
        }
    }
}

// MARK: - Requested Run

extension AskSessionStore {
    /// The run a notification, the Live Activity or a link names, once it is here. What they carry is the ID its Mac
    /// gave it, which is never the run's own.
    var requestedRun: BrowserAskThread? {
        if let notificationDestination { return chat(for: notificationDestination, allowingParent: false) }
        return requestedChatID.flatMap(chat).flatMap { $0.isArchived ? nil : $0 }
    }
}

/// Opens the run asked for from outside the window over whatever the window shows. The tab under it stays as it is, so
/// ↺ Page leads back to what the person was reading.
extension MobileBrowserRootModel {
    // MARK: - Variables

    /// The requested run and each locked Space in its way, while this window is the one to open it.
    var requestedRun: [UUID]? {
        guard OhmAIFeatures.shared.isEnabled, isSceneActive, hasPreparedBrowser, !browser.isPrivateBrowsing,
            let ask = askStore, let run = ask.requestedRun
        else { return nil }
        return [run.id] + ask.lockedSpaces(of: run)
    }

    // MARK: - Actions

    /// Opens the requested run, or shows the lock of a Space it touches, which the person opens or leaves. Answers the
    /// Space to come back to after that lock, which the next call takes as `origin`.
    func openRequestedRun(from origin: UUID? = nil) -> UUID? {
        guard let ask = askStore, let run = ask.requestedRun else { return nil }
        // Asking who the person is takes the window out of front for a moment.
        guard requestedRun != nil else { return origin }
        if let live = ask.liveSession, ask.takeover.isShowing(live, in: browser.windowID) { ask.dismiss(live) }
        send(.close)
        if let locked = ask.lockedSpaces(of: run).first {
            let origin = origin ?? (selectedSpaceIsLocked ? locked : shownSpaceID)
            if shownSpaceID != locked { selectSpace(locked) }
            return origin
        }
        ask.clearRequestedChat()
        if let origin, origin != shownSpaceID { selectSpace(origin) }
        // No run shows over a locked Space, even one that has nothing to do with it.
        if selectedSpaceIsLocked, let own = ask.spaceID(of: run) { selectSpace(own) }
        go(.chat(run.id))
        if stage != .chat(run.id) { pages.notices.show(MobileAgentRuns.missingRunNotice) }
        return nil
    }

    /// Calls off a run that is still on its way from its Mac, once the person leaves `stage`. Nil is the launch, which
    /// moves the window by itself.
    func callOffRun(after stage: VersoStage?) {
        guard stage != nil, isSceneActive, let ask = askStore, ask.requestedRun == nil else { return }
        ask.clearRequestedChat()
    }
}
