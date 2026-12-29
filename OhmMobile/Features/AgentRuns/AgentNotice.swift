import Foundation
import UserNotifications

/// What a notification says of a run, and which notifications still have something to say. Ohm and its notice extension
/// both use it, so one that came while Ohm was closed reads and clears like any other.
enum AgentNotice {
    // MARK: - Static Variables

    static let prefix = "agent."
    static let failurePrefix = "agent-failure."
    static let questionCategory = "\(prefix)question"
    static let followUpCategory = "\(prefix)followUp"
    static let allowAction = "\(prefix)allow"
    static let denyAction = "\(prefix)deny"
    static let replyAction = "\(prefix)reply"
    private static let runKey = "agentRun"

    /// Quick actions right on notifications: Yes, No, and Reply for questions that take yes or no, and Follow Up for
    /// finished or failed runs. All wait for the device to be unlocked.
    static var categories: Set<UNNotificationCategory> {
        let reply = UNTextInputNotificationAction(
            identifier: replyAction, title: String(localized: "Reply"), options: .authenticationRequired,
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: String(localized: "Send"),
            textInputPlaceholder: String(localized: "Send a message…"))
        let followUp = UNTextInputNotificationAction(
            identifier: replyAction, title: String(localized: "Follow Up"), options: .authenticationRequired,
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: String(localized: "Send"),
            textInputPlaceholder: String(localized: "Follow up…"))
        return [
            UNNotificationCategory(
                identifier: questionCategory,
                actions: [
                    UNNotificationAction(
                        identifier: allowAction, title: String(localized: "Allow"), options: .authenticationRequired,
                        icon: UNNotificationActionIcon(systemImageName: "checkmark")),
                    UNNotificationAction(
                        identifier: denyAction, title: String(localized: "Don’t Allow"),
                        options: .authenticationRequired, icon: UNNotificationActionIcon(systemImageName: "xmark")),
                    reply,
                ], intentIdentifiers: []),
            UNNotificationCategory(
                identifier: followUpCategory, actions: [followUp], intentIdentifiers: []),
        ]
    }

    // MARK: - Actions

    /// Gives `content` the latest call not `told` yet, and returns the ones told by now. With none left, the push came
    /// for one that is over, and stays passive and silent.
    static func word(
        _ content: UNMutableNotificationContent, for runs: [AgentRun], told: Set<String>,
        settings: AgentActivitySettings = .standard
    ) -> Set<String> {
        // A zone push names no chat. Never substitute an older host's unrelated call for a routed one.
        let legacy = runs.allSatisfy { $0.routedCallIDs == nil }
        let calls = runs.filter { run in
            run.calls && !run.isWatched && (run.routedCallIDs?.contains(run.callID) ?? legacy)
        }
        let next = calls.filter { !told.contains($0.deliveryID) }.max { $0.changedAt < $1.changedAt }
        if let next {
            fill(content, with: next, among: runs, settings: settings)
        } else {
            content.body = String(localized: "Nothing needs you now.")
            content.sound = nil
            content.interruptionLevel = .passive
            content.relevanceScore = 0
        }
        // One that is over never calls again, so only those that still do are kept.
        return Set(calls.map(\.deliveryID).filter { told.contains($0) || $0 == next?.deliveryID })
    }

    /// Puts what `run` says into `content`, including workspace, Mac (when several are linked), and duration.
    static func fill(
        _ content: UNMutableNotificationContent, with run: AgentRun, among runs: [AgentRun],
        settings: AgentActivitySettings = .standard
    ) {
        let visible = settings.redacted(run)
        content.title = visible.title.isEmpty ? String(localized: "Agents") : visible.title
        content.subtitle = subtitle(for: visible, among: runs)
        content.body = visible.words.isEmpty ? words(for: visible.state) : visible.words
        content.threadIdentifier = run.macID.uuidString + "/" + run.id.uuidString
        let hidden = isRedacted(visible)
        content.categoryIdentifier =
            if !hidden, visible.question?.takesYesOrNo == true {
                questionCategory
            } else if !hidden, visible.state == .finished || visible.state == .failed {
                followUpCategory
            } else {
                ""
            }
        content.sound = .default
        content.interruptionLevel =
            switch visible.state {
            case .needsYou, .failed: .timeSensitive
            case .finished: .active
            case .running, .unreachable: .passive
            }
        content.relevanceScore =
            switch visible.state {
            case .needsYou: 1
            case .failed: 0.8
            case .finished: 0.5
            case .running, .unreachable: 0
            }
        content.userInfo[AgentNotificationDestination.key] = run.destination.encoded
        content.userInfo[runKey] = (try? JSONEncoder().encode(visible)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func subtitle(for run: AgentRun, among runs: [AgentRun]) -> String {
        var parts: [String] = []
        if let workspace = run.workspaceName, !workspace.isEmpty { parts.append(workspace) }
        if Set(runs.map(\.macID)).count > 1, !run.macName.isEmpty { parts.append(run.macName) }
        if run.state == .finished || run.state == .failed {
            let total = Int(run.worked)
            if total >= 3600 {
                parts.append("\(total / 3600)h \((total % 3600) / 60)m")
            } else if total >= 60 {
                parts.append("\(total / 60)m \(total % 60)s")
            } else if total > 0 {
                parts.append("\(total)s")
            }
        }
        return parts.joined(separator: " · ")
    }

    static func destination(of content: UNNotificationContent) -> AgentNotificationDestination? {
        if let value = content.userInfo[AgentNotificationDestination.key] {
            return AgentNotificationDestination.decode(value)
        }
        return run(of: content)?.destination
    }

    static func dismiss(_ run: AgentRun) async {
        let center = UNUserNotificationCenter.current()
        let shown = await center.deliveredNotifications()
        let ids = shown.filter {
            destination(of: $0.request.content) == run.destination
        }.map { $0.request.identifier }
        center.removePendingNotificationRequests(withIdentifiers: [run.deliveryID])
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    static func run(of content: UNNotificationContent) -> AgentRun? {
        (content.userInfo[runKey] as? String).flatMap { try? JSONDecoder().decode(AgentRun.self, from: Data($0.utf8)) }
    }

    /// Whether `run` carries no private content, as for a Space that takes unlocking.
    static func isRedacted(_ run: AgentRun) -> Bool {
        run.title.isEmpty && run.words.isEmpty && run.workspaceName == nil
            && (run.question?.summary.isEmpty ?? true)
    }

    /// Distinguishes redacted (locked-Space or private) notifications from unredacted ones so locking clears old text.
    private static func deliveryKey(of run: AgentRun, settings: AgentActivitySettings = .standard) -> String {
        isRedacted(settings.redacted(run)) ? "\(run.deliveryID)#hidden" : run.deliveryID
    }

    /// The notifications on screen, by identifier, and what each calls for. A push nobody got to word names nothing.
    /// Failure banners carry `failurePrefix` and no run payload so `clear(_:except:)` removes stale ones too.
    static func delivered() async -> [String: String?] {
        let shown = await UNUserNotificationCenter.current().deliveredNotifications().filter {
            run(of: $0.request.content) != nil
                || $0.request.identifier.hasPrefix(failurePrefix)
                || $0.request.trigger is UNPushNotificationTrigger
        }
        return Dictionary(
            shown.map { notification in
                let id = notification.request.identifier
                let key =
                    run(of: notification.request.content).map { deliveryKey(of: $0) }
                    ?? (id.hasPrefix(failurePrefix) ? id : nil)
                return (id, key)
            },
            uniquingKeysWith: { $1 })
    }

    /// Takes away those of `shown` that no longer call according to `runs`, seen or answered on whichever device, and has
    /// the badge count the runs that do. `shown` is from before `runs` were read, so one that came since is never taken
    /// for old. One that names nothing stays while anything calls.
    static func clear(
        _ shown: [String: String?], except runs: [AgentRun], settings: AgentActivitySettings = .standard
    ) async {
        let center = UNUserNotificationCenter.current()
        let activeRuns = runs.filter { $0.calls && !$0.isWatched }
        let keys = Set(activeRuns.map { deliveryKey(of: $0, settings: settings) })
        let over = shown.filter { _, key in key.map { !keys.contains($0) } ?? keys.isEmpty }
        center.removeDeliveredNotifications(withIdentifiers: Array(over.keys))
        try? await center.setBadgeCount(activeRuns.count)
    }

    private static func words(for state: AgentRun.State) -> String {
        switch state {
        case .needsYou: String(localized: "Needs your answer to go on.")
        case .failed: String(localized: "Couldn’t finish.")
        case .finished: String(localized: "Done")
        case .running, .unreachable: ""
        }
    }
}
