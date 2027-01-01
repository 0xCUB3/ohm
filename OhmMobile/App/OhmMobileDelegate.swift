import UIKit
import UserNotifications

/// Takes what iOS hands the app outside its windows: iCloud's pushes, and what the person does to a notification.
@MainActor
final class OhmMobileDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    // MARK: - Types

    private struct PendingAction {
        let actionIdentifier: String
        let replyText: String?
        let run: AgentRun?
        let destination: AgentNotificationDestination

        init?(response: UNNotificationResponse) {
            let id = response.actionIdentifier
            switch id {
            case AgentNotice.allowAction, AgentNotice.denyAction, UNNotificationDefaultActionIdentifier:
                replyText = nil
            case AgentNotice.replyAction:
                guard let textResponse = response as? UNTextInputNotificationResponse else { return nil }
                replyText = textResponse.userText
            default:
                return nil
            }
            guard let target = AgentNotice.destination(of: response.notification.request.content) else { return nil }
            destination = target
            actionIdentifier = id
            run = AgentNotice.run(of: response.notification.request.content)
        }
    }

    // MARK: - Static Variables

    private static var pendingActions: [PendingAction] = []
    private static var pendingBackgroundTask: MobileBackgroundTask?
    private static var isDraining = false

    // MARK: - Actions - Lifecycle

    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(AgentNotice.categories)
        // Asks the person nothing: iCloud's pushes need it, and what may show is asked for later.
        application.registerForRemoteNotifications()
        return true
    }

    func application(_: UIApplication, didReceiveRemoteNotification _: [AnyHashable: Any]) async
        -> UIBackgroundFetchResult
    {
        await MobileAgentRuns.refreshInBackground()
    }

    // MARK: - Actions - Notifications

    /// A chat the person has in front of them needs no banner over it, and one the window asks about needs no second.
    func userNotificationCenter(_: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions
    {
        guard OhmAIFeatures.shared.isEnabled else { return [] }
        guard let run = AgentNotice.run(of: notification.request.content), let agentRuns = MobileAgentRuns.current
        else { return [.banner, .list, .sound] }
        if agentRuns.isShowing(run) { return [] }
        return agentRuns.isAsking(run) ? [.list, .sound] : [.banner, .list, .sound]
    }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let action = PendingAction(response: response) else { return }
        guard let agentRuns = MobileAgentRuns.current, !Self.isDraining else {
            Self.enqueue(action)
            return
        }
        await Self.perform(action, with: agentRuns)
    }

    /// Replays notification actions received during cold launch once `MobileAgentRuns` attaches.
    static func drainPendingActions(into agentRuns: MobileAgentRuns) {
        guard !isDraining, !pendingActions.isEmpty else { return }
        isDraining = true
        let actions = pendingActions
        pendingActions.removeAll()
        Task { @MainActor in
            defer {
                isDraining = false
                if pendingActions.isEmpty {
                    pendingBackgroundTask?.end()
                    pendingBackgroundTask = nil
                } else {
                    drainPendingActions(into: agentRuns)
                }
            }
            for action in actions {
                await perform(action, with: agentRuns)
            }
        }
    }

    private static func enqueue(_ action: PendingAction) {
        pendingActions.append(action)
        if pendingBackgroundTask == nil {
            pendingBackgroundTask = MobileBackgroundTask(named: "Pending notification action")
        }
    }

    private static func perform(_ action: PendingAction, with agentRuns: MobileAgentRuns) async {
        if action.actionIdentifier == UNNotificationDefaultActionIdentifier {
            await agentRuns.open(action.destination)
            return
        }
        guard let run = action.run, run.destination == action.destination else { return }
        switch action.actionIdentifier {
        case AgentNotice.allowAction: await agentRuns.answer(run, isAllowed: true)
        case AgentNotice.denyAction: await agentRuns.answer(run, isAllowed: false)
        case AgentNotice.replyAction:
            if let text = action.replyText {
                await agentRuns.sendReply(text, to: run)
            }
        default: break
        }
    }
}
