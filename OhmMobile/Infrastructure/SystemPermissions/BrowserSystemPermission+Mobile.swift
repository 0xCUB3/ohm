import AVFoundation
import CoreLocation
import UIKit
import UserNotifications

extension BrowserSystemPermission {
    // MARK: - Static Variables

    static var activationNotificationName: Notification.Name { UIApplication.didBecomeActiveNotification }

    // MARK: - Variables

    var settingsURL: URL? { URL(string: UIApplication.openSettingsURLString) }

    // MARK: - Actions

    func openSystemSettings() {
        guard let url = settingsURL else { return }
        UIApplication.shared.open(url)
    }

    @MainActor
    func requestFromSystem(
        current: BrowserSystemPermissionStatus, monitor: BrowserSystemPermissionMonitor
    ) async -> Bool {
        switch self {
        case .microphone:
            if current == .notAsked {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                await monitor.refresh()
                return monitor.isAllowed(self)
            }
        case .camera:
            if current == .notAsked {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                await monitor.refresh()
                return monitor.isAllowed(self)
            }
        case .notifications:
            if current == .notAsked {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                await monitor.refresh()
                return monitor.isAllowed(self)
            }
        case .location, .localNetwork, .screenRecording, .accessibility, .fullDiskAccess, .filesAndFolders,
            .speechRecognition:
            break
        }
        openSystemSettings()
        return false
    }

    static func makeLiveSource() -> BrowserSystemPermissionSource {
        BrowserSystemPermissionSource(
            status: { permission in
                switch permission {
                case .camera:
                    return BrowserSystemPermissionSource.captureStatus(for: .video)
                case .microphone:
                    return BrowserSystemPermissionSource.captureStatus(for: .audio)
                case .notifications:
                    return await BrowserSystemPermissionSource.notificationStatus()
                case .location:
                    return BrowserSystemPermissionSource.locationStatus()
                case .localNetwork, .screenRecording, .accessibility, .fullDiskAccess, .filesAndFolders,
                    .speechRecognition:
                    return .managedBySystem
                }
            },
            isAllowedSync: { permission in
                switch permission {
                case .camera: return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
                case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                case .location:
                    let s = CLLocationManager().authorizationStatus
                    return s == .authorizedAlways || s == .authorizedWhenInUse
                default: return false
                }
            },
            requestSystemPrompt: { _ in })
    }
}
