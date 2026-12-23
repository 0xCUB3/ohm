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
    nonisolated static let identifierPrefix = "ohm.ask.notification."

    // MARK: - Variables

    private unowned let application: BrowserMacApplication
    private let windows: BrowserMacWindows
    private let center = UNUserNotificationCenter.current()
    private var bell = AgentBell()
    /// What each chat calls for now, while it does.
    private var calls: [UUID: String] = [:]
    private var sender: OhmAgentRunSender?
    /// The chats `sender` tells of, which exist once the person opened Ask.
    private weak var knownAsk: AskSessionStore?
    private var isScreenOff = false
    private var ask: AskSessionStore? { application.intelligence?.ask }

    // MARK: - Initializers

    init(application: BrowserMacApplication, windows: BrowserMacWindows) {
        self.application = application
        self.windows = windows
        BrowserHostedWebNotificationSystemResponder.shared.askNotifier = self
        watchPresence()
        follow()
    }

    // MARK: - Actions

    private func follow() {
        let (runs, usesCloud) = withObservationTracking {
            (currentRuns(), application.sync.choice.usesICloud)
        } onChange: { [weak self] in
            // The change is made once this returns.
            Task { @MainActor in self?.follow() }
        }
        let due = bell.rings(for: runs)
        let old = calls
        calls = Dictionary(runs.filter(\.calls).map { ($0.id, $0.callID) }, uniquingKeysWith: { first, _ in first })
        for (id, call) in old where calls[id] != call { remove(id) }
        for run in due { Task { await notify(of: run) } }
        if let intelligence = application.intelligence, intelligence.ask !== knownAsk {
            knownAsk = intelligence.ask
            intelligence.ask.isPersonHere = isPersonHere
            sender = OhmAgentRunSender(bridge: intelligence.deviceLink.bridge) { [weak self] in
                self?.answer($0, isAllowed: $1)
            }
        }
        let isTold = { (run: AgentRun) in usesCloud && !self.isPrivate(run.id) }
        sender?.tell(runs.filter(isTold), rings: due.contains(where: isTold), isOn: usesCloud)
    }

    /// The runs of the chats this Mac itself runs, without the words of any in a Space that takes unlocking, since the
    /// device they show on can't tell whether it is unlocked.
    private func currentRuns() -> [AgentRun] {
        guard let ask else { return [] }
        return ask.threads.filter { $0.hostDeviceID == nil }.compactMap { chat in
            AgentRun(
                chat, isHidden: OhmMacDeviceLinkHost.takesUnlocking(chat, in: application.browser.core),
                isWatched: ask.isViewedOnScreen(chat.id))
        }
    }

    /// Whether chat `id` touches a private window's Space, which nothing outside this Mac hears of.
    private func isPrivate(_ id: UUID) -> Bool {
        let state = application.browser.core.state
        let spaceIDs = ask?.thread(id)?.referencedSpaceIDs { state.spaceID(forTab: $0) } ?? []
        return state.workspaces.values.contains { workspace in
            workspace.kind.isPrivate && workspace.spaces.models.contains { spaceIDs.contains($0.id) }
        }
    }

    /// Answers a question from a linked device that reached this Mac only by iCloud. A payment never is.
    private func answer(_ questionID: UUID, isAllowed: Bool) {
        let approval = ask?.threads.lazy.compactMap { chat in
            chat.turns.last?.pendingApprovals.first { $0.id == questionID }
        }.first
        guard approval?.takesYesOrNo == true else { return }
        ask?.answer(questionID, allowed: isAllowed)
    }

    // MARK: - Actions - Presence

    /// Whether the person can see Ohm's windows.
    private var isPersonHere: Bool { NSApp.isActive && !isScreenOff }

    private func watchPresence() {
        let app = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observe(name, in: app) { _ in }
        }
        let screens = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.screensDidSleepNotification, in: screens) { $0.isScreenOff = true }
        observe(NSWorkspace.screensDidWakeNotification, in: screens) { $0.isScreenOff = false }
        let system = DistributedNotificationCenter.default()
        observe(.init("com.apple.screenIsLocked"), in: system) { $0.isScreenOff = true }
        observe(.init("com.apple.screenIsUnlocked"), in: system) { $0.isScreenOff = false }
    }

    private func observe(
        _ name: Notification.Name, in center: NotificationCenter,
        _ change: @escaping @MainActor (OhmAskNotifier) -> Void
    ) {
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                change(self)
                self.ask?.isPersonHere = self.isPersonHere
            }
        }
    }

    // MARK: - Actions - Notifications

    private func notify(of run: AgentRun) async {
        guard UserDefaults.standard.object(forKey: Self.preferenceKey) as? Bool ?? true,
            run.state != .finished || !UserDefaults.standard.bool(forKey: Self.onlyWhenNeededKey),
            let ask, let thread = ask.thread(run.id), let turn = thread.turns.last,
            (try? await center.requestAuthorization(options: [.alert, .sound])) == true,
            // The person may have opened it meanwhile.
            calls[run.id] == run.callID
        else { return }
        let content = UNMutableNotificationContent()
        content.threadIdentifier = Self.identifierPrefix + run.id.uuidString
        content.sound = .default
        let isHidden =
            ask.isSpaceLocked.map {
                ask.visibleThread(id: run.id, within: AskScope(isSpaceLocked: $0, spaceIDForTab: spaceID)) == nil
            } ?? false
        content.title = isHidden ? String(localized: "Ask") : OrbitAgentBeadsController.taskTag(for: thread)
        content.body =
            switch run.state {
            case .needsYou: String(localized: "Needs your approval to go on.")
            case .failed: String(localized: "Couldn’t finish.")
            default: preview(of: turn, isHidden: isHidden)
            }
        try? await center.add(
            UNNotificationRequest(
                identifier: Self.identifierPrefix + run.id.uuidString, content: content, trigger: nil))
    }

    private func preview(of turn: BrowserAskTurn, isHidden: Bool) -> String {
        let text = isHidden ? "" : turn.plainReply
        return text.isEmpty ? String(localized: "Done") : String(text.prefix(160))
    }

    private func spaceID(forTab tabID: UUID) -> UUID? { ask?.spaceIDForTab?(tabID) }

    private func remove(_ id: UUID) {
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifierPrefix + id.uuidString])
    }

    /// Goes back to the chat whose notification the person clicked, where they had it.
    func open(identifier: String) {
        guard let id = UUID(uuidString: String(identifier.dropFirst(Self.identifierPrefix.count))), let ask else {
            return
        }
        NSApp.activate()
        let open = application.normalWindowModels()
        // A window that still shows it stays as the person left it.
        if let window = open.first(where: { shows(id, in: $0) }) {
            windows.bringForward(window.id)
            return
        }
        // Else the page it's about, with the chat beside it. A locked Space asks to be unlocked and shows no chat.
        if let tabID = ask.thread(id)?.boundTabID, let spaceID = spaceID(forTab: tabID),
            let window = open.first(where: { $0.browser.shownTab?.id == tabID })
                ?? application.normalWindowModels(over: spaceID).first
        {
            windows.bringForward(window.id)
            window.browser.selectSpace(spaceID)
            window.browser.selectTab(tabID)
            window.pages.select()
            window.chrome.askDrawerRequest = .show(id)
            return
        }
        // Else the Ask tab: the chat had no page, or it has closed.
        guard let context = windows.contextBringingBrowserWindowForward() else { return }
        ask.selectThread(
            id, within: AskScope(isSpaceLocked: ask.isSpaceLocked ?? { _ in false }, spaceIDForTab: spaceID))
        guard ask.selectedThreadID == id else { return }
        application.openAsk(in: context.browser)
        context.pages.select()
    }

    private func shows(_ id: UUID, in window: BrowserMacWindowModel) -> Bool {
        window.chrome.askDrawerThreadID == id
            || window.browser.shownTab?.nativeView == .ask && ask?.selectedThreadID == id
    }
}
