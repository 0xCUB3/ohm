import Foundation
import OhmCore
import OhmDeviceLink
import UIKit

extension OhmDeviceLinkBridge {
    // MARK: - Actions - Identity

    static func thisDevice() -> (name: String, kind: DeviceKind) {
        (isolatedName ?? UIDevice.current.name, UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone)
    }

    static func loadLocalIdentity(service: String) -> Task<DeviceIdentity, Never> {
        let device = thisDevice()
        return Task.detached(priority: .userInitiated) {
            DeviceLinkSharedStorage.loadOrCreateIdentity(service: service, name: device.name, kind: device.kind)
        }
    }
}
