import AppKit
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

    // MARK: - Actions - Power

    /// Pauses idle presence pings while the display sleeps, and re-verifies open links on wake.
    func installMacSleepObservers() {
        installSleepObservers { bridge in
            let center = NSWorkspace.shared.notificationCenter
            let sleepObserver = center.addObserver(
                forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
            ) { [weak bridge] _ in
                MainActor.assumeIsolated { bridge?.setScreenAsleep(true) }
            }
            let wakeObserver = center.addObserver(
                forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
            ) { [weak bridge] _ in
                MainActor.assumeIsolated { bridge?.setScreenAsleep(false) }
            }
            return {
                center.removeObserver(sleepObserver)
                center.removeObserver(wakeObserver)
            }
        }
    }
}
