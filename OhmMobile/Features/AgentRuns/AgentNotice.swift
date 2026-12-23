import Foundation
import UserNotifications

/// What a notification says of a run, and which notifications still have something to say. Ohm and its notice extension
/// both use it, so one that came while Ohm was closed reads and clears like any other.
enum AgentNotice {
    // MARK: - Static Variables

    static let questionCategory = "agent.question"
    static let allowAction = "agent.allow"
    static let denyAction = "agent.deny"
    private static let runKey = "agentRun"

    /// Yes and No right on the notification, for a question that takes them. Both wait for the device to be unlocked.
    static var categories: Set<UNNotificationCategory> {
        [
            UNNotificationCategory(
                identifier: questionCategory,
                actions: [
                    UNNotificationAction(
                        identifier: allowAction, title: String(localized: "Allow"), options: .authenticationRequired,
                        icon: UNNotificationActionIcon(systemImageName: "checkmark")),
                    UNNotificationAction(
                        identifier: denyAction, title: String(localized: "Don’t Allow"),
                        options: .authenticationRequired, icon: UNNotificationActionIcon(systemImageName: "xmark")),
                ], intentIdentifiers: [])
        ]
    }

    // MARK: - Actions

    /// Gives `content` the latest call not `told` yet, and returns the ones told by now. With none left, the push came
    /// for one that is over, and says so without a sound.
    static func word(_ content: UNMutableNotificationContent, for runs: [AgentRun], told: Set<String>) -> Set<String> {
        let calls = runs.filter { $0.calls && !$0.isWatched }
        let next = calls.filter { !told.contains($0.callID) }.max { $0.changedAt < $1.changedAt }
        if let next {
            fill(content, with: next, among: runs)
        } else {
            content.body = String(localized: "Nothing needs you now.")
            content.sound = nil
            content.interruptionLevel = .passive
        }
        // One that is over never calls again, so only those that still do are kept.
        return Set(calls.map(\.callID).filter { told.contains($0) || $0 == next?.callID })
    }

    /// Puts what `run` says into `content`, naming its Mac when `runs` come from several.
    private static func fill(_ content: UNMutableNotificationContent, with run: AgentRun, among runs: [AgentRun]) {
        content.title = run.title.isEmpty ? String(localized: "Ask") : run.title
        content.subtitle = Set(runs.map(\.macID)).count > 1 ? run.macName : ""
        content.body = run.words.isEmpty ? words(for: run.state) : run.words
        content.threadIdentifier = run.id.uuidString
        content.categoryIdentifier = run.question?.takesYesOrNo == true ? questionCategory : ""
        content.sound = .default
        content.userInfo[runKey] = (try? JSONEncoder().encode(run)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func run(of content: UNNotificationContent) -> AgentRun? {
        (content.userInfo[runKey] as? String).flatMap { try? JSONDecoder().decode(AgentRun.self, from: Data($0.utf8)) }
    }

    /// The notifications on screen, by identifier, and what each calls for. A push nobody got to word names nothing.
    static func delivered() async -> [String: String?] {
        let shown = await UNUserNotificationCenter.current().deliveredNotifications().filter {
            run(of: $0.request.content) != nil || $0.request.trigger is UNPushNotificationTrigger
        }
        return Dictionary(
            shown.map { ($0.request.identifier, run(of: $0.request.content)?.callID) }, uniquingKeysWith: { $1 })
    }

    /// Takes away those of `shown` that no longer call according to `runs`, seen or answered on whichever device, and has
    /// the badge count the runs that do. `shown` is from before `runs` were read, so one that came since is never taken
    /// for old. One that names nothing stays while anything calls.
    static func clear(_ shown: [String: String?], except runs: [AgentRun]) async {
        let center = UNUserNotificationCenter.current()
        let calls = Set(runs.filter { $0.calls && !$0.isWatched }.map(\.callID))
        let over = shown.filter { _, call in call.map { !calls.contains($0) } ?? calls.isEmpty }
        center.removeDeliveredNotifications(withIdentifiers: Array(over.keys))
        try? await center.setBadgeCount(calls.count)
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
