import Foundation
import Security
import UserNotifications

/// Words an agent's notification before it shows, while Ohm is closed. iCloud's push says only that something rang:
/// what it is comes from the person's own iCloud, and a run seen or answered meanwhile is no longer told.
final class AgentNoticeService: UNNotificationServiceExtension {
    // MARK: - Static Variables

    /// The calls told already, so that of two that rang at once each shows once.
    private static let toldKey = "toldCalls"
    private static let sharedPreferenceService = "app.ohm.browser.preferences"
    private static let aiEnabledKey = "ohm.ai.enabled"
    private static let selectionLock = NSLock()
    private static var aiEnabled: Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: sharedPreferenceService,
            kSecAttrAccount: aiEnabledKey,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return true }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8)
        else { return false }
        return value != "0"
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
            if !Task.isCancelled, Self.aiEnabled, let reports = try? await AgentRunCloud()?.reports(),
                !Task.isCancelled, Self.aiEnabled
            {
                let settings = AgentActivitySettings.loadShared()
                let clankerMode = AgentActivitySettings.sharedClankerMode
                let macs = AgentActivitySettings.sharedMacIDs
                let runs = reports.filter { macs?.contains($0.macID) != false }.flatMap(\.runs)
                // Two pushes can arrive together. Claim a routed call once across extension instances.
                Self.selectionLock.withLock {
                    let told = Set(UserDefaults.standard.stringArray(forKey: Self.toldKey) ?? [])
                        .union(delivered.compactMap(\.deliveryID))
                    let updated = AgentNotice.word(
                        shown.content, for: runs, told: told, settings: settings, clankerMode: clankerMode)
                    UserDefaults.standard.set(Array(updated), forKey: Self.toldKey)
                }
                await AgentNotice.clear(delivered, from: reports, macs: macs, settings: settings)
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
