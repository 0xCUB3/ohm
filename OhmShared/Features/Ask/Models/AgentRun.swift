import Foundation

/// An agent's work in a chat, as the devices that don't run it see it. The Mac that runs the chat says what it is, and
/// notifications, the app's badge and the Live Activity are all drawn from this one value.
///
/// A run lasts until the person knows how it went: while it is there it is at work, or it calls for them. Once they
/// saw the reply or the failure, on any device, it calls for nobody, and is told as seen for a little while longer.
struct AgentRun: Codable, Hashable, Sendable, Identifiable {
    // MARK: - Types

    enum State: String, Codable, Sendable {
        case running, needsYou, finished, failed
        /// Its Mac had it at work when last heard from. Only the device that lost the Mac says so.
        case unreachable
    }

    /// What a run waits for the person to answer.
    struct Question: Codable, Hashable, Sendable {
        let id: UUID
        let summary: String
        /// Whether a yes or no from outside Ohm will do. A payment, a sign-in and a folder are seen to in the chat.
        let takesYesOrNo: Bool
    }

    // MARK: - Static Variables

    /// How long an outcome is news to a device that didn't see it happen.
    static let outcomeLife: TimeInterval = 15 * 60

    // MARK: - Variables

    /// The chat, by its Mac's ID for it.
    let id: UUID
    let turnID: UUID
    /// The Mac that runs it, which a Mac adds as it tells other devices.
    var macID = UUID(uuid: UUID_NULL)
    var macName = ""
    var state: State
    /// The chat's title, and in a few words what the agent does, asks or came to. Empty for a chat in a Space that
    /// takes unlocking.
    var title = ""
    var words = ""
    var workspaceName: String? = nil
    var providerTitle: String? = nil
    var stepCount: Int? = nil
    var startedAt: Date
    var changedAt: Date
    var question: Question?
    /// Whether the person has the chat in front of them on some device, which leaves nothing to tell them.
    var isWatched = false
    var parentSessionID: UUID?
    /// Nil is a legacy snapshot. A new host writes an empty list for a silent update.
    var routedCallIDs: [String]?
    /// Since when it is `running` only in that background work it started goes on. An older device reads it as at work.
    var waitsSince: Date?
    /// How much of its time went by waiting for the person, which is not time it worked.
    var waited: TimeInterval?
    /// Whether the person stopped it, which is neither done nor failed. An older device reads it as finished.
    var isStopped: Bool?
    /// Whether the person saw how it went, on whichever device. It is told a while longer, so that a device can tell a
    /// run that ended from one it hears nothing of.
    var isSeen: Bool?
    /// Since when nothing confirmed it. Only the device that hears nothing says so.
    var quietSince: Date?

    var redacted: AgentRun {
        var copy = self
        copy.title = ""
        copy.words = ""
        copy.workspaceName = nil
        copy.providerTitle = nil
        copy.stepCount = nil
        copy.question = question.map { Question(id: $0.id, summary: "", takesYesOrNo: false) }
        return copy
    }

    var deliveryID: String { macID.uuidString + "/" + callID }
    var destination: AgentNotificationDestination {
        AgentNotificationDestination(
            hostDeviceID: macID == UUID(uuid: UUID_NULL) ? nil : macID, sessionID: id, threadID: id,
            turnID: turnID, questionID: question?.id, parentSessionID: parentSessionID)
    }

    /// Whether the person has something to answer or read.
    var calls: Bool { [.needsYou, .finished, .failed].contains(state) && isSeen != true }

    /// Whether it has yet to end, as far as is known.
    var isOpen: Bool { ![.finished, .failed].contains(state) }

    var isWaiting: Bool { state == .running && waitsSince != nil }

    /// Where a clock that shows only the time it worked begins.
    var workedSince: Date { startedAt.addingTimeInterval(waited ?? 0) }

    /// How long it worked in the end.
    var worked: TimeInterval { max(0, changedAt.timeIntervalSince(workedSince)) }

    /// Names what the run calls for: the same for as long as it is the same question, reply or failure.
    var callID: String {
        [id.uuidString, turnID.uuidString, state.rawValue, question?.id.uuidString ?? ""].joined(separator: "/")
    }

    /// The run without what changes from one moment to the next, for telling whether there is news.
    var outline: AgentRun {
        var outline = self
        if !calls {
            outline.words = ""
            outline.stepCount = nil
        }
        return outline
    }

    /// The run once the person answered its question, before its Mac says so.
    var answered: AgentRun {
        var answered = self
        answered.state = .running
        answered.question = nil
        answered.words = ""
        answered.waitsSince = nil
        return answered
    }

    private var rank: Int {
        switch state {
        case .needsYou: 0
        case .running: isWaiting ? 2 : 1
        case .unreachable: 3
        case .failed: 4
        case .finished: 5
        }
    }

    // MARK: - Actions

    /// The run once the person stopped it at `date`, before its Mac says so.
    func stopped(at date: Date) -> AgentRun {
        var stopped = self
        (stopped.state, stopped.changedAt) = (.finished, date)
        (stopped.isStopped, stopped.isSeen) = (true, true)
        (stopped.question, stopped.waitsSince, stopped.words) = (nil, nil, "")
        return stopped
    }

    /// Orders runs by urgency: those waiting for the person, then at work, waiting for background work, unreachable,
    /// failed, and finished, newest first within each group.
    static func ranked(_ runs: [AgentRun]) -> [AgentRun] {
        runs.sorted { ($0.rank, $1.changedAt, $0.id.uuidString) < ($1.rank, $0.changedAt, $1.id.uuidString) }
    }

    /// `runs` as the person knows them: a chat stands for the subagents it is at work with. One that asks something
    /// stands for itself, and for the chat that only waits on its answer.
    static func withoutSubagents(_ runs: [AgentRun]) -> [AgentRun] {
        let open = Set(runs.filter(\.isOpen).map(\.id))
        let asking = Set(runs.filter { $0.state == .needsYou && $0.question != nil }.compactMap(\.parentSessionID))
        return runs.filter { run in
            if run.state == .needsYou { return run.question != nil || !asking.contains(run.id) }
            return run.parentSessionID.map { !open.contains($0) } ?? true
        }
    }

    /// The run to show where there is room for one.
    static func lead(of runs: [AgentRun]) -> AgentRun? { ranked(runs).first }
}

/// Says which runs to tell the person of, each question, reply and failure once, and none they are watching.
///
/// A reply or failure rings only when the bell knew its turn at work, so marking an old chat unread stays quiet.
struct AgentBell {
    // MARK: - Types

    private struct Chat: Hashable {
        let host: UUID
        let session: UUID
    }

    // MARK: - Variables

    /// A private input prompt has a call ID even when there is no approval ID.
    private var open: [Chat: (turnID: UUID, rungCall: String?)] = [:]

    // MARK: - Actions

    /// A host supplies a complete list. A linked device may hear from only some of its Macs at a time.
    mutating func rings(
        for runs: [AgentRun], reporting: Set<UUID>? = nil, linked: Set<UUID>? = nil
    ) -> [AgentRun] {
        let chats = Set(runs.map { Chat(host: $0.macID, session: $0.id) })
        open = open.filter { chat, _ in
            guard linked?.contains(chat.host) != false else { return false }
            return reporting?.contains(chat.host) == false || chats.contains(chat)
        }
        return runs.filter { run in
            let chat = Chat(host: run.macID, session: run.id)
            switch run.state {
            case .running, .unreachable:
                if open[chat]?.turnID != run.turnID { open[chat] = (run.turnID, nil) }
                return false
            case .needsYou:
                let isKnown = open[chat]?.turnID == run.turnID
                if !isKnown { open[chat] = (run.turnID, nil) }
                guard !run.isWatched, open[chat]?.rungCall != run.callID else { return false }
                open[chat]?.rungCall = run.callID
                return true
            case .finished, .failed:
                if run.isSeen == true { open[chat] = nil }
                guard open[chat]?.turnID == run.turnID, !run.isWatched else { return false }
                open[chat] = nil
                return true
            }
        }
    }
}

/// The host's chat identity survives reconnects even when the local cache assigns a different thread ID.
struct AgentNotificationDestination: Codable, Hashable, Sendable {
    // MARK: - Static Variables

    static let key = "ohm.ask.destination"

    // MARK: - Variables

    var version = 1
    var hostDeviceID: UUID?
    let sessionID: UUID
    var threadID: UUID?
    var turnID: UUID?
    var questionID: UUID?
    var parentSessionID: UUID?

    var encoded: Data? { try? JSONEncoder().encode(self) }

    // MARK: - Actions

    static func decode(_ value: Any?) -> Self? {
        guard let data = value as? Data, let target = try? JSONDecoder().decode(Self.self, from: data),
            target.version == 1
        else { return nil }
        return target
    }
}

/// The host ranks fresh reports by availability, then most recent input, then stable device identity.
extension AgentNotificationRouter {
    // MARK: - Types

    struct Device: Sendable {
        let id: UUID
        let isMac: Bool
        let awake: Bool
        let unlocked: Bool
        let foreground: Bool
        let idleAge: TimeInterval
        let viewed: Set<UUID>
    }

    enum Route: Equatable {
        case suppress
        case device(UUID)
        case cloud
    }

    // MARK: - Actions

    static func route(session: UUID, devices: [Device]) -> Route {
        let available = devices.filter { $0.awake && $0.unlocked }.sorted {
            ($0.idleAge, $0.id.uuidString) < ($1.idleAge, $1.id.uuidString)
        }
        let active = available.filter { $0.isMac && $0.idleAge < 120 }
        let foreground = active.first { $0.foreground }
        let mobile = available.first { !$0.isMac && $0.foreground }
        let viewed = available.contains { $0.foreground && $0.viewed.contains(session) }
        let priority = AgentNotificationRouter().decision(
            viewed: viewed, foregroundMac: foreground != nil, activeMac: !active.isEmpty, mobile: mobile != nil)
        let choices: [Route] = [
            .suppress, foreground.map { .device($0.id) } ?? .cloud,
            active.first.map { .device($0.id) } ?? .cloud, mobile.map { .device($0.id) } ?? .cloud, .cloud,
        ]
        return choices[priority]
    }
}

struct AgentNotificationRouter {
    // MARK: - Actions

    // gdp: law viewed_suppresses: viewed implies result == 0
    // gdp: law foreground_mac_wins: (!viewed && foregroundMac) implies result == 1
    // gdp: law active_mac_precedes_mobile: (!viewed && !foregroundMac && activeMac) implies result == 2
    // gdp: law mobile_foreground: (!viewed && !foregroundMac && !activeMac && mobile) implies result == 3
    // gdp: law cloud_fallback: (!viewed && !foregroundMac && !activeMac && !mobile) implies result == 4
    func decision(viewed: Bool, foregroundMac: Bool, activeMac: Bool, mobile: Bool) -> Int {
        if viewed { return 0 }
        if foregroundMac { return 1 }
        if activeMac { return 2 }
        if mobile { return 3 }
        return 4
    }
}
