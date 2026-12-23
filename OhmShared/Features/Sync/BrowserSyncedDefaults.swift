import Foundation

/// Keeps the settings this app stores itself the same on the person's devices:
/// tells the core what they are whenever one changes, and stores what another
/// device set. The core names which these are, and no other key is ever read.
@MainActor
final class BrowserSyncedDefaults {
    // MARK: - Variables

    private let core: OhmKernel
    private let defaults: UserDefaults
    private var kept: [PlatformSettingValue]?
    private var following: (any NSObjectProtocol)?

    // MARK: - Initializers

    init(core: OhmKernel, defaults: UserDefaults = .standard) {
        self.core = core
        self.defaults = defaults
        core.platformSettingsHandler = { [weak self] in self?.store($0) }
        keep()
        following = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.keep() } }
    }

    // MARK: - Actions

    private func keep() {
        let values = PlatformSetting.all.map { setting in
            let value = defaults.object(forKey: setting.name)
            let text = value as? String
            return PlatformSettingValue(setting: setting, flag: text == nil ? value as? Bool : nil, text: text)
        }
        guard values != kept else { return }
        kept = values
        _ = try? core.send(KeepPlatformSettings(values: values))
    }

    private func store(_ values: [PlatformSettingValue]) {
        for value in values { defaults.set(value.flag ?? value.text, forKey: value.setting.name) }
        BrowserDeviceAppearanceStore.shared.reload()
    }
}
