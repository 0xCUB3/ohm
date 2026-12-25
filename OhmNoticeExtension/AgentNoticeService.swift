import UserNotifications

/// Words an agent's notification before it shows, while Ohm is closed. iCloud's push says only that something rang:
/// what it is comes from the person's own iCloud, and a run seen or answered meanwhile is no longer told.
final class AgentNoticeService: UNNotificationServiceExtension {
    // MARK: - Static Variables

    /// The calls told already, so that of two that rang at once each shows once.
    private static let toldKey = "toldCalls"
    private static let selectionLock = NSLock()
    private static var aiEnabled: Bool {
        let group = "group.app.ohm.browser"
        // Without the shared container this process cannot verify the app's preference.
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil,
            let defaults = UserDefaults(suiteName: group)
        else { return false }
        return defaults.object(forKey: "ohm.ai.enabled") as? Bool ?? true
    }

    // MARK: - Variables

    private var work: Task<Void, Never>?
    private var giveUp: (() -> Void)?

    // MARK: - Actions

    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler show: @escaping (UNNotificationContent) -> Void
    ) {
        guard Self.aiEnabled else { return show(UNMutableNotificationContent()) }
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        nonisolated(unsafe) let shown = (content: content, show: show)
        giveUp = { shown.show(Self.aiEnabled ? shown.content : UNMutableNotificationContent()) }
        work = Task {
            let delivered = await AgentNotice.delivered()
            if !Task.isCancelled, Self.aiEnabled, let runs = try? await AgentRunCloud()?.runs(),
                !Task.isCancelled, Self.aiEnabled
            {
                // Two pushes can arrive together. Claim a routed call once across extension instances.
                Self.selectionLock.withLock {
                    let told = Set(UserDefaults.standard.stringArray(forKey: Self.toldKey) ?? [])
                        .union(delivered.values.compactMap { $0?.split(separator: "#").first.map(String.init) })
                    let updated = AgentNotice.word(shown.content, for: runs, told: told)
                    UserDefaults.standard.set(Array(updated), forKey: Self.toldKey)
                }
                await AgentNotice.clear(delivered, except: runs)
            }
            guard !Task.isCancelled else { return }
            shown.show(Self.aiEnabled ? shown.content : UNMutableNotificationContent())
        }
    }

    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        giveUp?()
    }
}
