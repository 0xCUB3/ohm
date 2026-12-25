import Foundation
import UserNotifications

/// Bridges `UNUserNotificationCenterDelegate` callbacks onto the main actor.
///
/// `UNUserNotificationCenter` holds its delegate weakly and calls it from an
/// arbitrary queue, so the delegate is a shared forwarder retained independently
/// of the notification producer. The unchecked conformance is sound because
/// every stored property is main-actor isolated and only `Sendable` values cross
/// the hop.
final class BrowserHostedWebNotificationSystemResponder:
    NSObject,
    UNUserNotificationCenterDelegate,
    @unchecked Sendable
{
    @MainActor static let shared = BrowserHostedWebNotificationSystemResponder()

    @MainActor weak var hostedPageOwner: BrowserHostedWebNotificationSystemCenter?
    @MainActor private var pendingAsk: AgentNotificationDestination?
    @MainActor weak var askNotifier: OhmAskNotifier? {
        didSet {
            guard let askNotifier, let pendingAsk else { return }
            self.pendingAsk = nil
            askNotifier.open(pendingAsk)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let systemIdentifier = response.notification.request.identifier
        let actionIdentifier = response.actionIdentifier
        let value = response.notification.request.content.userInfo[AgentNotificationDestination.key]
        let destination = AgentNotificationDestination.decode(value)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if systemIdentifier.hasPrefix(
                BrowserHostedWebNotificationSystemCenter.systemIdentifierPrefix
            ) {
                hostedPageOwner?.receive(
                    systemIdentifier: systemIdentifier,
                    actionIdentifier: actionIdentifier
                )
            } else if systemIdentifier.hasPrefix(OhmAskNotifier.identifierPrefix),
                actionIdentifier == UNNotificationDefaultActionIdentifier
            {
                let legacy = UUID(uuidString: String(systemIdentifier.dropFirst(OhmAskNotifier.identifierPrefix.count)))
                guard let target = destination ?? legacy.map({ AgentNotificationDestination(sessionID: $0) }) else {
                    return
                }
                if let askNotifier { askNotifier.open(target) } else { pendingAsk = target }
            }
        }
        completionHandler()
    }

    /// Keeps notifications visible while Ohm is frontmost. A
    /// website usually posts *because* the person is browsing, so suppressing
    /// the banner would drop the only signal the notification carries.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler:
            @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
