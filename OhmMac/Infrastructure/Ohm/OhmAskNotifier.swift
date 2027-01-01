import AppKit
import Observation
import UserNotifications

/// Tells the person when a chat finishes, fails or waits for them and they aren't looking at it, in another tab as much
/// as in another app: through macOS here, and through iCloud on a linked iPhone or iPad. `AgentBell` says when for both.
/// A click goes back to where they had the chat.
@MainActor
final class OhmAskNotifier {
    // MARK: - Static Variables

    static let preferenceKey = "ohm.ask.notifies"
    /// Whether a chat that finished stays quiet, and only one that waits or failed calls.
    static let onlyWhenNeededKey = "ohm.ask.notifiesOnlyWhenNeeded"
    /// Whether a background chat plays a subtle chime when it finishes.
    static let completionSoundKey = "ohm.ask.completionSound"
    nonisolated static let identifierPrefix = "ohm.ask.notification."

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let windows: BrowserMacWindows
    private let center = UNUserNotificationCenter.current()
    private var bell = AgentBell()
    /// What each chat calls for now, while it does.
    private var calls: [UUID: AgentRun] = [:]
    private var sharedCalls: Set<String> = []
    private var cloudCalls: Set<String> = []
    private let restoreWindow: () -> UUID?
    private var sender: OhmAgentRunSender?
    /// The chats `sender` tells of, which exist once the person opened Ask.
    private weak var knownAsk: AskSessionStore?
    private var isLocked = OhmAskNotifier.currentSessionIsLocked()
    private var isAsleep = false
    private var isDisplayAsleep = false
    private var followScheduled = false
    private var destinationExpiry: Task<Void, Never>?
    private var destinationSync: Task<Void, Never>?
    private var presenceObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var ask: AskSessionStore? { application.intelligence?.ask }

    // MARK: - Initializers

    init(application: BrowserMacApplication, windows: BrowserMacWindows, restoreWindow: @escaping () -> UUID?) {
        self.restoreWindow = restoreWindow
        self.application = application
        self.windows = windows
        BrowserHostedWebNotificationSystemResponder.shared.askNotifier = self
        watchPresence()
        follow()
    }

    isolated deinit {
        destinationExpiry?.cancel()
        destinationSync?.cancel()
        for (center, observer) in presenceObservers {
            center.removeObserver(observer)
        }
    }

    // MARK: - Actions

    private func follow() {
        followScheduled = false
        let (runs, usesCloud) = withObservationTracking {
            (currentRuns(), application.sync.choice.usesICloud)
        } onChange: { [weak self] in
            // The change is made once this returns; coalesce rapid token bursts into one pass.
            Task { @MainActor [weak self] in
                guard let self, !self.followScheduled else { return }
                self.followScheduled = true
                await Task.yield()
                self.follow()
            }
        }
        if let intelligence = application.intelligence, intelligence.ask !== knownAsk {
            knownAsk = intelligence.ask
            let bridge = intelligence.deviceLink.bridge
            bridge.localPresence = { [weak self] in
                guard let self else { return (false, false, false, 0) }
                return (!isAsleep, !isLocked, isPersonHere, idleAge)
            }
            bridge.receiveNotification = { [weak self] in await self?.notify(of: $0, remote: true) ?? false }
            bridge.dismissNotification = { [weak self] in self?.remove($0) }
            intelligence.ask.isPersonHere = isPersonHere
            bridge.publishPresence()
            sender = OhmAgentRunSender(bridge: bridge) { [weak self] in
                self?.answer($0, isAllowed: $1)
            }
        }
        let due = bell.rings(for: runs)
        let old = calls
        calls = Dictionary(
            runs.filter { $0.calls && !$0.isWatched }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        let previouslyShared = sharedCalls
        sharedCalls = Set(calls.values.filter { !isPrivate($0.id) }.map(\.callID))
        for (id, run) in old where calls[id]?.callID != run.callID {
            cloudCalls.remove(run.callID)
            remove(run)
            if previouslyShared.contains(run.callID), let bridge = ask?.deviceLink.bridge,
                let dismiss = bridge.dismissPeers
            {
                Task {
                    var dismissed = run
                    dismissed.macID = await bridge.identity().deviceID
                    await dismiss(dismissed)
                }
            }
        }
        publish(runs, usesCloud: usesCloud)
        for run in due { Task { await route(run) } }
    }

    private func publish(_ runs: [AgentRun], usesCloud: Bool, rings: Set<String> = []) {
        let shared = runs.filter { usesCloud && !isPrivate($0.id) }.map { run in
            var copy = run
            copy.routedCallIDs = cloudCalls.contains(run.callID) && !run.isWatched ? [run.callID] : []
            return copy
        }
        sender?.tell(shared, rings: rings, isOn: usesCloud)
    }

    private func route(_ run: AgentRun) async {
        guard let ask, enabled(for: run) else { return }
        let bridge = ask.deviceLink.bridge
        let localID = UUID(uuid: UUID_NULL)
        var failed: Set<UUID> = []
        while let current = calls[run.id], current.callID == run.callID,
            !ask.isViewedOnScreen(run.id), enabled(for: current)
        {
            let local = AgentNotificationRouter.Device(
                id: localID, isMac: true, awake: !isAsleep, unlocked: !isLocked,
                foreground: isPersonHere, idleAge: idleAge, viewed: ask.viewedSessions(on: nil))
            let peers = bridge.notificationPeers?() ?? []
            let route = AgentNotificationRouter.route(
                session: run.id, devices: ([local] + peers).filter { !failed.contains($0.id) })
            if route == .suppress { return }
            if isPrivate(run.id) {
                _ = await notify(of: current)
                return
            }
            if case .device(let id) = route {
                if id == localID {
                    if await notify(of: current) { return }
                } else {
                    let identity = await bridge.identity()
                    guard var message = calls[run.id], message.callID == run.callID,
                        !isPrivate(run.id), !ask.isViewedOnScreen(run.id), enabled(for: message)
                    else { return }
                    message.macID = identity.deviceID
                    message.macName = identity.name
                    if await bridge.notifyPeer?(message, id) == true { return }
                }
                failed.insert(id)
                continue
            }
            if application.sync.choice.usesICloud, sender != nil, bridge.pairedDevices.contains(where: { !$0.isMac }) {
                cloudCalls.insert(run.callID)
                publish(currentRuns(), usesCloud: true, rings: [run.callID])
            } else if !failed.contains(localID) {
                _ = await notify(of: current)
            }
            return
        }
    }

    /// The runs of the chats this Mac itself runs, without the words of any in a Space that takes unlocking, since the
    /// device they show on can't tell whether it is unlocked.
    private func currentRuns() -> [AgentRun] {
        guard OhmAIFeatures.shared.isEnabled, let ask else { return [] }
        return ask.threads.filter { $0.hostDeviceID == nil && !$0.isEphemeralOffload }.compactMap { chat in
            AgentRun(
                chat, in: ask, isHidden: OhmMacDeviceLinkHost.takesUnlocking(chat, in: application.browser.core))
        }
    }

    /// Whether chat `id` touches a private window's Space, which nothing outside this Mac hears of.
    private func isPrivate(_ id: UUID) -> Bool {
        guard let ask, let chat = ask.threadMetadata(id) else { return true }
        return ask.touchesPrivateSpace(chat)
    }

    /// Answers a question from a linked device that reached this Mac only by iCloud. A payment never is.
    private func answer(_ questionID: UUID, isAllowed: Bool) {
        guard OhmAIFeatures.shared.isEnabled, let ask else { return }
        let approval = ask.threads.lazy.filter { [self] chat in
            chat.hostDeviceID == nil && !isPrivate(chat.id) && ask.isVisible(chat)
                && !OhmMacDeviceLinkHost.takesUnlocking(chat, in: application.browser.core)
        }.compactMap { chat in
            chat.turns.last?.pendingApprovals.first { $0.id == questionID }
        }.first
        guard approval?.takesYesOrNo == true else { return }
        ask.answer(questionID, allowed: isAllowed)
    }

    // MARK: - Actions - Presence

    /// Whether the person can see Ohm's windows.
    private var isPersonHere: Bool {
        NSApp.isActive && !isLocked && !isAsleep && !isDisplayAsleep
            && application.normalWindowModels().contains {
                guard let window = windows.window(for: $0.id) else { return false }
                return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
            }
    }

    private var idleAge: TimeInterval {
        // CoreGraphics defines kCGAnyInputEventType as all bits set. Swift doesn't import the macro.
        guard let anyInputEventType = CGEventType(rawValue: .max) else { return .infinity }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInputEventType)
    }

    private func watchPresence() {
        let app = NotificationCenter.default
        for name in [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
        ] {
            observe(name, in: app) { _ in }
        }
        let screens = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.screensDidSleepNotification, in: screens) { $0.isDisplayAsleep = true }
        observe(NSWorkspace.screensDidWakeNotification, in: screens) { $0.isDisplayAsleep = false }
        observe(NSWorkspace.willSleepNotification, in: screens) { $0.isAsleep = true }
        observe(NSWorkspace.didWakeNotification, in: screens) { $0.isAsleep = false }
        let system = DistributedNotificationCenter.default()
        observe(.init("com.apple.screenIsLocked"), in: system) { $0.isLocked = true }
        observe(.init("com.apple.screenIsUnlocked"), in: system) { $0.isLocked = false }
    }

    private static func currentSessionIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    private func observe(
        _ name: Notification.Name, in center: NotificationCenter,
        _ change: @escaping @MainActor (OhmAskNotifier) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                change(self)
                if self.ask?.isPersonHere != self.isPersonHere {
                    self.ask?.isPersonHere = self.isPersonHere
                } else {
                    self.ask?.deviceLink.bridge.publishPresence()
                }
            }
        }
        presenceObservers.append((center, token))
    }

    // MARK: - Actions - Notifications

    private func enabled(for run: AgentRun) -> Bool {
        OhmAIFeatures.shared.isEnabled && (UserDefaults.standard.object(forKey: Self.preferenceKey) as? Bool ?? true)
            && (run.state != .finished || !UserDefaults.standard.bool(forKey: Self.onlyWhenNeededKey))
    }

    private func notify(of run: AgentRun, remote: Bool = false) async -> Bool {
        guard enabled(for: run), let ask else { return false }
        let settings = await center.notificationSettings()
        if remote {
            guard !isAsleep, !isLocked, idleAge < 120 else { return false }
            guard [.authorized, .provisional].contains(settings.authorizationStatus) else { return false }
        } else if settings.authorizationStatus == .notDetermined {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true,
                calls[run.id]?.callID == run.callID
            else { return false }
        } else if ![.authorized, .provisional].contains(settings.authorizationStatus) {
            return false
        }
        guard enabled(for: run) else { return false }
        let thread = ask.chat(for: run.destination, allowingParent: false)
        if let thread, ask.isViewedOnScreen(thread.id) { return true }
        let hidden = thread.map { !ask.isVisible($0) || $0.takesUnlocking } ?? true
        let content = UNMutableNotificationContent()
        content.userInfo[AgentNotificationDestination.key] = run.destination.encoded
        content.threadIdentifier = Self.identifierPrefix + run.macID.uuidString + "/" + run.id.uuidString
        let chime =
            run.state == .finished && UserDefaults.standard.bool(forKey: Self.completionSoundKey)
            && settings.soundSetting == .enabled && !isLocked && !isAsleep
        content.sound = chime ? nil : .default
        content.title = hidden || run.title.isEmpty ? AgentTerminology.shared.title : run.title
        content.body =
            switch run.state {
            case .needsYou:
                run.question == nil && !hidden && !run.words.isEmpty
                    ? String(run.words.prefix(160)) : String(localized: "Needs your approval to go on.")
            case .failed: String(localized: "Couldn’t finish.")
            default: hidden || run.words.isEmpty ? String(localized: "Done") : String(run.words.prefix(160))
            }
        do {
            try await center.add(
                .init(identifier: Self.identifierPrefix + run.deliveryID, content: content, trigger: nil))
        } catch { return false }
        guard enabled(for: run), remote || calls[run.id]?.callID == run.callID,
            thread.map({ !ask.isViewedOnScreen($0.id) }) ?? true
        else {
            remove(run)
            return true
        }
        if chime, !isLocked, !isAsleep { NSSound(named: NSSound.Name("Glass"))?.play() }
        return true
    }

    private func remove(_ run: AgentRun) {
        let ids = [Self.identifierPrefix + run.deliveryID, Self.identifierPrefix + run.id.uuidString]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func open(_ destination: AgentNotificationDestination) {
        guard OhmAIFeatures.shared.isEnabled else { return }
        let ask = application.ohm.activate().ask
        NSApp.activate()
        let thread = ask.chat(for: destination)
        let open = application.normalWindowModels().filter { windows.isBrowserWindowOpen($0.id) }
        let matching = open.first { window in
            guard let thread else { return false }
            return ask.current(in: window.browser.shownSpace?.id)?.id == thread.id
                && (window.chrome.isAskDrawerPresented || window.browser.shownTab?.nativeView == .ask)
        }
        let preferred = thread.flatMap { ask.preferredPlacement(for: $0.id) }
        let space = thread.flatMap { ask.spaceID(of: $0) }
        let askWindow = open.first { $0.browser.shownTab?.nativeView == .ask }
        let sidebarWindow = open.first { $0.chrome.isAskDrawerPresented }
        let spaceWindow = space.flatMap { targetSpace in open.first { $0.browser.shownSpace?.id == targetSpace } }
        let preferredWindowID: UUID? =
            switch preferred {
            case .tab: (askWindow ?? spaceWindow)?.id
            case .sidebar:
                (open.first { $0.browser.shownSpace?.id == space && $0.browser.shownTab?.nativeView != .ask }
                    ?? sidebarWindow ?? spaceWindow)?.id
            case nil: askWindow?.id
            }
        guard let id = matching?.id ?? preferredWindowID ?? open.first?.id ?? restoreWindow() else { return }
        destinationExpiry?.cancel()
        destinationSync?.cancel()
        ask.notificationWindowID = id
        ask.notificationDestination = destination
        windows.window(for: id)?.deminiaturize(nil)
        windows.bringForward(id)
        destinationExpiry = Task { [weak ask] in
            guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
            ask?.clearNotificationDestination(in: id, matching: destination)
        }
        if thread == nil {
            destinationSync = Task {
                if let host = destination.hostDeviceID { await ask.syncChats(with: host) }
                guard !Task.isCancelled, ask.chat(for: destination) == nil else { return }
                ask.clearNotificationDestination(in: id, matching: destination)
            }
        }
    }
}

extension AskSessionStore {
    // MARK: - Mutators

    func clearNotificationDestination(in windowID: UUID, matching target: AgentNotificationDestination? = nil) {
        guard notificationWindowID == windowID, target == nil || notificationDestination == target else { return }
        notificationDestination = nil
        notificationWindowID = nil
    }
}
