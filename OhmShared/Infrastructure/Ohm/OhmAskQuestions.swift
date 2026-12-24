import Foundation
import OhmCore
import Security

/// What Ask still asks the person in Full Access, which they choose in Settings for this Mac alone.
///
/// It lives in this app's own Keychain group rather than in the preferences: no sync carries it, no linked Mac can set
/// it, and neither `defaults write` nor another program an agent runs can turn a question off. Every question is what it
/// falls back to whenever the Keychain doesn't answer.
enum OhmAskQuestions {
    // MARK: - Static Variables

    /// Named for the payments switch it began as, whose choice someone may still have here.
    private static var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecUseDataProtectionKeychain: true,
            kSecAttrService: "app.ohm.browser.ask", kSecAttrAccount: "payments-without-asking",
            kSecAttrSynchronizable: false,
        ]
    }
    private static let noQuestions = Data("none".utf8)
    /// Stands in for the Keychain in a run that keeps credentials in memory.
    @MainActor private static var volatileItem: Data?
    private static let isVolatile =
        ProcessInfo.processInfo.environment["OHM_USE_IN_MEMORY_CREDENTIALS"] == "1"

    // MARK: - Actions

    @MainActor static var current: FullAccessQuestions {
        if isVolatile { return questions(storedAs: volatileItem) }
        var item: CFTypeRef?
        SecItemCopyMatching(query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &item)
        return questions(storedAs: item as? Data)
    }

    /// What the kept `item` means. The payments switch left a single 1.
    static func questions(storedAs item: Data?) -> FullAccessQuestions {
        switch item {
        case noQuestions: .none
        case Data([1]): .exceptPayments
        default: .standard
        }
    }

    /// Turns every question off once the person proves it is them. Answers what is asked from now on.
    @MainActor
    static func askNothing(
        authenticator: any BrowserDeviceAuthenticating = SystemBrowserDeviceAuthenticator()
    ) async -> FullAccessQuestions {
        let reason = String(localized: "let Ask pay and send private text without asking you")
        guard (try? await authenticator.authenticate(reason: reason)) == true else { return current }
        askEverything()
        let item = query.merging([
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecValueData: noQuestions,
        ]) { $1 }
        if isVolatile { volatileItem = noQuestions } else { SecItemAdd(item as CFDictionary, nil) }
        return current
    }

    @MainActor
    @discardableResult
    static func askEverything() -> FullAccessQuestions {
        if isVolatile { volatileItem = nil } else { SecItemDelete(query as CFDictionary) }
        return current
    }
}
