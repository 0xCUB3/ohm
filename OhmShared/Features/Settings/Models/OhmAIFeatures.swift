import Foundation
import Observation

/// Device-local switch controlling Ohm's AI features (Ask, agents, memory, MCP, activity watcher,
/// and device simulator). Defaults to enabled so existing installs keep AI on until turned off.
@Observable
@MainActor
final class OhmAIFeatures {
    // MARK: - Static Variables

    static let shared = OhmAIFeatures(noticeDefaults: noticeSuite)
    private static var noticeSuite: UserDefaults? {
        #if os(iOS)
            let group = "group.app.ohm.browser"
            guard !BrowserLaunchEnvironment.current.requiresIsolation,
                FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil
            else { return nil }
            return UserDefaults(suiteName: group)
        #else
            return nil
        #endif
    }
    static let storageKey = "ohm.ai.enabled"

    // MARK: - Variables

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if (defaults.object(forKey: Self.storageKey) as? Bool ?? true) != isEnabled {
                defaults.set(isEnabled, forKey: Self.storageKey)
            }
            noticeDefaults?.set(isEnabled, forKey: Self.storageKey)
        }
    }

    @ObservationIgnored private let noticeDefaults: UserDefaults?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: (any NSObjectProtocol)?

    // MARK: - Initializers

    init(defaults: UserDefaults = .standard, noticeDefaults: UserDefaults? = nil) {
        self.noticeDefaults = noticeDefaults
        self.defaults = defaults
        self.isEnabled = defaults.object(forKey: Self.storageKey) as? Bool ?? true
        noticeDefaults?.set(isEnabled, forKey: Self.storageKey)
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
            noticeDefaults?.set(enabled, forKey: Self.storageKey)
        } else {
            isEnabled = enabled
        }
    }

    private func reload() {
        let stored = defaults.object(forKey: Self.storageKey) as? Bool ?? true
        if stored != isEnabled { isEnabled = stored }
    }
}
