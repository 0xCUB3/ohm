import Foundation
import Observation
#if os(iOS)
    import Security
#endif

/// Device-local switch controlling Ohm's AI features (Ask, agents, memory, MCP, activity watcher,
/// and device simulator). Defaults to enabled so existing installs keep AI on until turned off.
@Observable
@MainActor
final class OhmAIFeatures {
    // MARK: - Static Variables

    static let shared = OhmAIFeatures(syncsNoticePreference: true)
    static let storageKey = "ohm.ai.enabled"
    private static let sharedPreferenceService = "app.ohm.browser.preferences"

    // MARK: - Variables

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if (defaults.object(forKey: Self.storageKey) as? Bool ?? true) != isEnabled {
                defaults.set(isEnabled, forKey: Self.storageKey)
            }
            if syncsNoticePreference { Self.writeSharedNoticePreference(isEnabled) }
        }
    }

    @ObservationIgnored private let syncsNoticePreference: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: (any NSObjectProtocol)?

    // MARK: - Initializers

    init(defaults: UserDefaults = .standard, syncsNoticePreference: Bool = false) {
        self.syncsNoticePreference = syncsNoticePreference
        self.defaults = defaults
        self.isEnabled = defaults.object(forKey: Self.storageKey) as? Bool ?? true
        if syncsNoticePreference { Self.writeSharedNoticePreference(isEnabled) }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    // MARK: - Mutators

    func setEnabled(_ enabled: Bool) {
        if isEnabled == enabled {
            if syncsNoticePreference { Self.writeSharedNoticePreference(enabled) }
        } else {
            isEnabled = enabled
        }
    }

    private func reload() {
        let stored = defaults.object(forKey: Self.storageKey) as? Bool ?? true
        if stored != isEnabled { isEnabled = stored }
    }

    private static func writeSharedNoticePreference(_ enabled: Bool) {
        #if os(iOS)
            guard !BrowserLaunchEnvironment.current.requiresIsolation else { return }
            let value = Data((enabled ? "1" : "0").utf8)
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: sharedPreferenceService,
                kSecAttrAccount: storageKey,
            ]
            let attributes: [CFString: Any] = [
                kSecValueData: value,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                var add = query
                add[kSecValueData] = value
                add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                _ = SecItemAdd(add as CFDictionary, nil)
            }
        #endif
    }
}
