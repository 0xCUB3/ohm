import UIKit
import UserNotifications

/// Takes what iOS hands the app outside its windows: iCloud's pushes, and what the person does to a notification.
final class OhmMobileDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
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
        await MobileAgentRuns.current?.refresh()
        return .newData
    }

    /// A chat the person has in front of them needs no banner over it.
    func userNotificationCenter(_: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions
    {
        let run = AgentNotice.run(of: notification.request.content)
        return run.map { MobileAgentRuns.current?.isShowing($0) == true } == true ? [] : [.banner, .list, .sound]
    }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        var run = AgentNotice.run(of: response.notification.request.content)
        // One the extension didn't get to word names no run, so it is about the one that needs the person most.
        if run == nil { run = await MobileAgentRuns.current?.lead() }
        guard let run else { return }
        switch response.actionIdentifier {
        case AgentNotice.allowAction: await MobileAgentRuns.current?.answer(run, isAllowed: true)
        case AgentNotice.denyAction: await MobileAgentRuns.current?.answer(run, isAllowed: false)
        case AgentNotice.replyAction:
            if let textResponse = response as? UNTextInputNotificationResponse {
                await MobileAgentRuns.current?.sendReply(textResponse.userText, to: run)
            }
        case UNNotificationDefaultActionIdentifier: await UIApplication.shared.open(run.link)
        default: break
        }
    }
}
