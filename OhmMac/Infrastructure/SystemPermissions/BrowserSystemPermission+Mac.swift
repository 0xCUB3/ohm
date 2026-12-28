import AVFoundation
import AppKit
import CoreLocation
import Speech
import UserNotifications

extension BrowserSystemPermission {
    // MARK: - Static Variables

    static var activationNotificationName: Notification.Name { NSApplication.didBecomeActiveNotification }

    // MARK: - Variables

    var tccService: String? {
        switch self {
        case .screenRecording: "ScreenCapture"
        case .accessibility: "Accessibility"
        case .fullDiskAccess: "SystemPolicyAllFiles"
        case .filesAndFolders: nil
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .speechRecognition: "SpeechRecognition"
        case .notifications: nil
        case .location: nil
        case .localNetwork: nil
        }
    }

    var settingsURL: URL? {
        switch self {
        case .screenRecording: BrowserSystemSettingsPage.screenRecording
        case .accessibility: BrowserSystemSettingsPage.accessibility
        case .fullDiskAccess: BrowserSystemSettingsPage.fullDiskAccess
        case .filesAndFolders: BrowserSystemSettingsPage.files
        case .camera: BrowserSystemSettingsPage.camera
        case .microphone: BrowserSystemSettingsPage.microphone
        case .speechRecognition: BrowserSystemSettingsPage.speechRecognition
        case .notifications: BrowserSystemSettingsPage.notifications
        case .location: BrowserSystemSettingsPage.location
        case .localNetwork: BrowserSystemSettingsPage.localNetwork
        }
    }

    // MARK: - Actions

    func guideInstruction(appName: String) -> String {
        if requiresRelaunch {
            return String(
                localized:
                    "Turn on \(appName) in \(title), then quit and reopen \(appName). If it’s already on from an older build, reset it below."
            )
        }
        return String(
            localized:
                "Turn on \(appName) in \(title) so this continues automatically. If it’s already on from an older build, reset it below."
        )
    }

    func openSystemSettings() {
        guard let url = settingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    func requestFromSystem(
        current: BrowserSystemPermissionStatus, monitor: BrowserSystemPermissionMonitor
    ) async -> Bool {
        switch self {
        case .accessibility, .screenRecording, .fullDiskAccess:
            let granted = await BrowserPermissionGuide.shared.grant(self)
            await monitor.refresh()
            return granted
        case .microphone:
            if current == .notAsked {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                await monitor.refresh()
                return monitor.isAllowed(self)
            }
            openSystemSettings()
            return false
        case .camera:
            if current == .notAsked {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                await monitor.refresh()
                return monitor.isAllowed(self)
            }
            openSystemSettings()
            return false
        case .speechRecognition:
            if current == .notAsked,
                Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
            {
                await Self.askForSpeechRecognition()
                await monitor.refresh()
                return monitor.isAllowed(self)
            }
            openSystemSettings()
            return false
        case .notifications:
            if current == .notAsked {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                await monitor.refresh()
                return monitor.isAllowed(self)
            }
            openSystemSettings()
            return false
        case .location, .filesAndFolders, .localNetwork:
            openSystemSettings()
            return false
        }
    }

    static func makeLiveSource() -> BrowserSystemPermissionSource {
        BrowserSystemPermissionSource(
            status: { permission in
                switch permission {
                case .screenRecording:
                    return CGPreflightScreenCaptureAccess() ? .allowed : .denied
                case .accessibility:
                    return AXIsProcessTrusted() ? .allowed : .denied
                case .fullDiskAccess, .filesAndFolders, .localNetwork:
                    return .managedBySystem
                case .camera:
                    return BrowserSystemPermissionSource.captureStatus(for: .video)
                case .microphone:
                    return BrowserSystemPermissionSource.captureStatus(for: .audio)
                case .speechRecognition:
                    switch SFSpeechRecognizer.authorizationStatus() {
                    case .authorized: return .allowed
                    case .notDetermined: return .notAsked
                    case .denied: return .denied
                    case .restricted: return .restricted
                    @unknown default: return .managedBySystem
                    }
                case .notifications:
                    return await BrowserSystemPermissionSource.notificationStatus()
                case .location:
                    return BrowserSystemPermissionSource.locationStatus()
                }
            },
            isAllowedSync: { permission in
                switch permission {
                case .screenRecording: return CGPreflightScreenCaptureAccess()
                case .accessibility: return AXIsProcessTrusted()
                case .camera: return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
                case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                case .speechRecognition: return SFSpeechRecognizer.authorizationStatus() == .authorized
                case .location:
                    return CLLocationManager().authorizationStatus == .authorizedAlways
                case .fullDiskAccess, .filesAndFolders, .notifications, .localNetwork:
                    return false
                }
            },
            requestSystemPrompt: { permission in
                switch permission {
                case .accessibility:
                    // The name of `kAXTrustedCheckOptionPrompt`, which Swift 6 can't read from here.
                    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                case .screenRecording:
                    _ = CGRequestScreenCaptureAccess()
                default:
                    break
                }
            })
    }

    private nonisolated static func askForSpeechRecognition() async {
        await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { _ in done.resume() }
        }
    }
}
