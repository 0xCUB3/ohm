import Foundation
import OhmCore
import OhmDeviceLink
import UIKit

extension OhmDeviceLinkBridge {
    // MARK: - Actions - Identity

    static func loadLocalIdentity(service: String) -> Task<DeviceIdentity, Never> {
        let (name, kind) = (
            UIDevice.current.name,
            UIDevice.current.userInterfaceIdiom == .pad ? DeviceKind.iPad : .iPhone
        )
        return Task.detached(priority: .userInitiated) {
            DeviceLinkSharedStorage.loadOrCreateIdentity(service: service, name: name, kind: kind)
        }
    }
}
