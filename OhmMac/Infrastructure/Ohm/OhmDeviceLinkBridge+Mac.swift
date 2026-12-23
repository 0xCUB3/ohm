import Foundation
import OhmCore
import OhmDeviceLink

extension OhmDeviceLinkBridge {
    // MARK: - Actions - Identity

    /// What this Mac is called, which can take the system a moment to say.
    nonisolated static func thisDevice() async -> (name: String, kind: DeviceKind) {
        await Task.detached(priority: .userInitiated) {
            let name = Host.current().localizedName ?? String(localized: "Mac")
            return (isolatedName ?? name, name.localizedCaseInsensitiveContains("book") ? .macBook : .macDesktop)
        }.value
    }

    static func loadLocalIdentity(service: String) -> Task<DeviceIdentity, Never> {
        Task.detached(priority: .userInitiated) {
            let device = await thisDevice()
            return DeviceLinkSharedStorage.loadOrCreateIdentity(service: service, name: device.name, kind: device.kind)
        }
    }
}
