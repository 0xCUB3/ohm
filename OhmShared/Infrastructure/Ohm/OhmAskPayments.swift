import Foundation
import OhmCore
import Security

/// Whether Ask may pay in Full Access without asking, which the person turns on in Settings for this Mac alone.
///
/// It lives in this app's own Keychain group rather than in the preferences: no sync carries it, no linked Mac can set
/// it, and neither `defaults write` nor another program an agent runs can turn it on. Off is what it falls back to
/// whenever the Keychain doesn't answer.
enum OhmAskPayments {
    // MARK: - Static Variables

    private static var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecUseDataProtectionKeychain: true,
            kSecAttrService: "app.ohm.browser.ask", kSecAttrAccount: "payments-without-asking",
            kSecAttrSynchronizable: false,
        ]
    }
    /// Stands in for the Keychain in a run that keeps credentials in memory.
    @MainActor private static var volatileChoice = false
    private static let isVolatile =
        ProcessInfo.processInfo.environment["OHM_USE_IN_MEMORY_CREDENTIALS"] == "1"

    // MARK: - Actions

    @MainActor static var areAllowed: Bool {
        if isVolatile { return volatileChoice }
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Turns payments without asking on or off. Answers whether the choice was kept.
    @MainActor
    @discardableResult
    static func allow(_ allowed: Bool) -> Bool {
        guard !isVolatile else {
            volatileChoice = allowed
            return true
        }
        guard allowed else {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let item = query.merging([
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecValueData: Data([1]),
        ]) { $1 }
        let status = SecItemAdd(item as CFDictionary, nil)
        return status == errSecSuccess || status == errSecDuplicateItem
    }
}
