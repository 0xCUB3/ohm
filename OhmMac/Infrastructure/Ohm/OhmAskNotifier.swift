import AppKit
import Observation
import UserNotifications

/// Tells the person through macOS when a chat finishes, fails or waits for them and they aren't looking at it,
/// in another tab as much as in another app. A click goes back to where they had the chat.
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
    private var states: [UUID: BrowserAskLifecycleState] = [:]
    private var ask: AskSessionStore? { application.intelligence?.ask }

    // MARK: - Initializers

    init(application: BrowserMacApplication, windows: BrowserMacWindows) {
        self.application = application
        self.windows = windows
        BrowserHostedWebNotificationSystemResponder.shared.askNotifier = self
        follow()
    }

    // MARK: - Actions

    private func follow() {
        let new = withObservationTracking {
            Dictionary(
                (ask?.threads ?? []).map { ($0.id, $0.lifecycleState) }, uniquingKeysWith: { first, _ in first })
        } onChange: { [weak self] in
            // The change is made once this returns.
            Task { @MainActor in self?.follow() }
        }
        let old = states
        states = new
        for (id, state) in new where old[id] != nil && old[id] != state {
            if Self.calls(for: state, after: old[id]) {
                Task { await notify(of: id, state: state) }
            } else {
                remove(id)
            }
        }
        for id in old.keys where new[id] == nil { remove(id) }
    }

    /// Whether a chat that comes to `state` has something for the person.
    static func calls(for state: BrowserAskLifecycleState, after old: BrowserAskLifecycleState?) -> Bool {
        if state == .needsInput { return old != .needsInput }
        guard old == .working || old == .needsInput else { return false }
        return state != .working && state != .settled && state != .draft
    }

    private func notify(of id: UUID, state: BrowserAskLifecycleState) async {
        guard UserDefaults.standard.object(forKey: Self.preferenceKey) as? Bool ?? true,
            [.needsInput, .failed].contains(state) || !UserDefaults.standard.bool(forKey: Self.onlyWhenNeededKey),
            let ask, let thread = ask.thread(id), let turn = thread.turns.last,
            // Another device asked, and answers there.
            turn.remoteMessageID == nil,
            // Stopping a chat is the person's own doing, as is the message that takes a reply over.
            state == .needsInput || turn.state == .done || turn.state.failureMessage != nil,
            !(NSApp.isActive && ask.isViewedOnScreen(id))
        else { return }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        // The person may have opened it meanwhile.
        guard states[id] == state else { return }
        let content = UNMutableNotificationContent()
        content.threadIdentifier = Self.identifierPrefix + id.uuidString
        content.sound = .default
        let isHidden =
            ask.isSpaceLocked.map {
                ask.visibleThread(id: id, within: AskScope(isSpaceLocked: $0, spaceIDForTab: spaceID)) == nil
            } ?? false
        content.title = isHidden ? String(localized: "Ask") : OrbitAgentBeadsController.taskTag(for: thread)
        content.body =
            switch state {
            case .needsInput: String(localized: "Needs your approval to go on.")
            case .failed: String(localized: "Couldn’t finish.")
            default: preview(of: turn, isHidden: isHidden)
            }
        try? await center.add(
            UNNotificationRequest(identifier: Self.identifierPrefix + id.uuidString, content: content, trigger: nil))
    }

    private func preview(of turn: BrowserAskTurn, isHidden: Bool) -> String {
        let text = isHidden ? "" : OrbitAgentBeadsController.plainPreview(turn.reply)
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
