import Foundation
import UserNotifications

/// What a notification says of a run, and which notifications still have something to say. Ohm and its notice extension
/// both use it, so one that came while Ohm was closed reads and clears like any other.
struct AgentNotice: Sendable {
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

    // MARK: - Types

    struct Update: Sendable {
        let removed: [String]
        let badge: Int
    }

    // MARK: - Variables

    let identifier: String
    let deliveryID: String?
    private let destination: AgentNotificationDestination?
    private let changedAt: Date?
    private let hidden: Bool

    // MARK: - Initializers

    /// A failure can name just a chat. A push the extension couldn't word names nothing.
    init?(_ request: UNNotificationRequest) {
        let run = Self.run(of: request.content)
        let target = run?.destination ?? Self.destination(of: request.content)
        guard
            target != nil || request.identifier.hasPrefix(Self.failurePrefix)
                || request.trigger is UNPushNotificationTrigger
        else { return nil }
        identifier = request.identifier
        deliveryID = run?.deliveryID
        destination = target
        changedAt = run?.changedAt
        hidden = run.map(Self.isRedacted) ?? false
    }

    // MARK: - Actions

    /// Gives `content` the latest call not `told` yet, and returns the ones told by now. With none left, the push came
    /// for one that is over, and stays passive and silent.
    static func word(
        _ content: UNMutableNotificationContent, for runs: [AgentRun], told: Set<String>,
        settings: AgentActivitySettings = .standard, clankerMode: Bool = false
    ) -> Set<String> {
        // A zone push names no chat. Never substitute an older host's unrelated call for a routed one.
        let legacy = runs.allSatisfy { $0.routedCallIDs == nil }
        let calls = runs.filter { run in
            run.calls && !run.isWatched && (run.routedCallIDs?.contains(run.callID) ?? legacy)
        }
        let next = calls.filter { !told.contains($0.deliveryID) }.max { $0.changedAt < $1.changedAt }
        if let next {
            fill(content, with: next, among: runs, settings: settings, clankerMode: clankerMode)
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
        settings: AgentActivitySettings = .standard, clankerMode: Bool = false
    ) {
        let visible = settings.redacted(run)
        content.title =
            visible.title.isEmpty
            ? (clankerMode ? String(localized: "Clankers") : String(localized: "Agents")) : visible.title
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

    static func run(of content: UNNotificationContent) -> AgentRun? {
        (content.userInfo[runKey] as? String).flatMap { try? JSONDecoder().decode(AgentRun.self, from: Data($0.utf8)) }
    }

    /// Whether `run` carries no private content, as for a Space that takes unlocking.
    static func isRedacted(_ run: AgentRun) -> Bool {
        run.title.isEmpty && run.words.isEmpty && run.workspaceName == nil
            && (run.question?.summary.isEmpty ?? true)
    }

    // MARK: - Actions - Clearing

    static func delivered() async -> [AgentNotice] {
        await UNUserNotificationCenter.current().deliveredNotifications().compactMap { AgentNotice($0.request) }
    }

    /// Silence from a linked Mac preserves its notices unless a specific call was read here.
    /// A push with no destination waits for every linked Mac to report or for the last one to be unlinked.
    static func update(
        _ shown: [AgentNotice], from reports: [AgentRunReport], macs: Set<UUID>? = nil,
        readHere: Set<String> = [], settings: AgentActivitySettings = .standard
    ) -> Update {
        let linked = reports.filter { macs?.contains($0.macID) != false }
        let reported = Set(linked.map(\.macID))
        let active = linked.flatMap(\.runs).filter { $0.calls && !$0.isWatched && !readHere.contains($0.deliveryID) }
        let known = macs ?? Set(shown.compactMap { $0.destination?.hostDeviceID })
        let allQuiet = macs?.isEmpty == true || (!reported.isEmpty && known.isSubset(of: reported) && active.isEmpty)
        var badge = active.count
        let removed = shown.compactMap { notice -> String? in
            guard let mac = notice.destination?.hostDeviceID else { return allQuiet ? notice.identifier : nil }
            if macs?.contains(mac) == false || notice.deliveryID.map(readHere.contains) == true {
                return notice.identifier
            }
            guard reported.contains(mac) else {
                badge += 1
                return nil
            }
            let remains = active.contains { run in
                guard run.macID == mac else { return false }
                guard let deliveryID = notice.deliveryID else { return run.id == notice.destination?.sessionID }
                return run.deliveryID == deliveryID && isRedacted(settings.redacted(run)) == notice.hidden
            }
            return remains ? nil : notice.identifier
        }
        return Update(removed: removed, badge: badge)
    }

    /// Take the snapshot before fetching reports so a new notification can't be mistaken for an old one.
    static func clear(
        _ shown: [AgentNotice], from reports: [AgentRunReport], macs: Set<UUID>? = nil,
        readHere: Set<String> = [], settings: AgentActivitySettings = .standard
    ) async {
        let result = update(shown, from: reports, macs: macs, readHere: readHere, settings: settings)
        guard !reports.isEmpty || macs?.isEmpty == true || !readHere.isEmpty || !result.removed.isEmpty else { return }
        await apply(result)
    }

    /// Queued approvals share a waiting time and a later secret prompt can carry the turn's start time.
    /// Only the delivery ID distinguishes calls within a turn. Failure banners have just the turn to go by.
    static func update(_ shown: [AgentNotice], dismissing run: AgentRun, among runs: [AgentRun]) -> Update {
        func dismisses(_ target: AgentNotificationDestination, deliveryID: String?, changedAt: Date?) -> Bool {
            guard target.hostDeviceID == run.destination.hostDeviceID, target.sessionID == run.id else { return false }
            if target.turnID == run.turnID { return deliveryID == nil || deliveryID == run.deliveryID }
            return changedAt.map { $0 <= run.changedAt } ?? false
        }

        var calls = Set(
            runs.filter {
                $0.calls && !$0.isWatched
                    && !dismisses($0.destination, deliveryID: $0.deliveryID, changedAt: $0.changedAt)
            }.map(\.deliveryID))
        let removed = shown.compactMap { notice -> String? in
            guard let target = notice.destination else { return nil }
            if dismisses(target, deliveryID: notice.deliveryID, changedAt: notice.changedAt) {
                return notice.identifier
            }
            calls.insert(notice.deliveryID ?? notice.identifier)
            return nil
        }
        return Update(removed: removed, badge: calls.count)
    }

    static func dismiss(_ run: AgentRun, among runs: [AgentRun]) async {
        let shown = await delivered()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [run.deliveryID])
        await apply(update(shown, dismissing: run, among: runs))
    }

    private static func apply(_ update: Update) async {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: update.removed)
        try? await center.setBadgeCount(update.badge)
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
