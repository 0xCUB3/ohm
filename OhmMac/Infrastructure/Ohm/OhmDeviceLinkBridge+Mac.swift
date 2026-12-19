import Foundation
import OhmDeviceLink

extension OhmDeviceLinkBridge {
    // MARK: - Actions - Identity

    static func loadLocalIdentity(service: String) -> Task<DeviceIdentity, Never> {
        Task.detached(priority: .userInitiated) {
            let name = Host.current().localizedName ?? String(localized: "Mac")
            return DeviceLinkSharedStorage.loadOrCreateIdentity(
                service: service,
                name: name,
                kind: name.localizedCaseInsensitiveContains("book") ? .macBook : .macDesktop
            )
        }
    }
}
