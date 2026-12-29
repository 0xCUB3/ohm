import AVFoundation
import SwiftUI

/// Shows the site permission requests of the page this view shows, each as
/// the platform's `BrowserSitePermissionAlert` on the page's own window. A
/// page no window shows waits, and its request ends unanswered.
struct BrowserSitePermissionHost: ViewModifier {
    // MARK: - Variables

    let page: BrowserPlatformPage
    @State private var host = UUID()
    @State private var attached: BrowserPagePermissionController?
    @State private var asking: BrowserSitePermissionAlert?

    func body(content: Content) -> some View {
        content
            .task(id: page.sitePermissionRequests.current?.id ?? page.corePage.id) {
                guard !Task.isCancelled else { return }
                if attached !== page.sitePermissionRequests {
                    detach()
                    attached = page.sitePermissionRequests
                    attached?.attachHost(host)
                }
                await ask()
            }
            .onDisappear(perform: detach)
    }

    // MARK: - Actions - Asking

    private func detach() {
        attached?.detachHost(host)
        attached = nil
        asking?.close()
        asking = nil
    }

    private func ask() async {
        asking?.close()
        asking = nil
        let requests = page.sitePermissionRequests
        guard let request = requests.current else { return }
        let deadline = ContinuousClock.now + BrowserPagePermissionController.defaultHostGrace
        while page.pageEngine.nativeView.window == nil, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard !Task.isCancelled, attached === requests, requests.current?.id == request.id else { return }
        guard let window = page.pageEngine.nativeView.window else {
            return requests.resolve(request.id, response: nil)
        }
        let alert = BrowserSitePermissionAlert(request)
        asking = alert
        alert.show(on: window) { requests.resolve(request.id, response: $0) }
    }
}

/// Rechecks the system grant after the person returns from Settings. Only a
/// previous denial merits recovery, never a restriction or a fresh refusal.
@MainActor
final class BrowserRecoveringConsent: BrowserSystemConsenting {
    private let system: BrowserSystemConsent
    private let recover: @MainActor (SitePermission) async -> Void

    init(_ system: BrowserSystemConsent, recover: @escaping @MainActor (SitePermission) async -> Void) {
        self.system = system
        self.recover = recover
    }

    func consents(to permission: SitePermission) async -> Bool {
        if permission.isMedia {
            let devices = permission.components.isEmpty ? [permission] : permission.components
            for device in devices {
                let type: AVMediaType = device == .camera ? .video : .audio
                if AVCaptureDevice.authorizationStatus(for: type) == .denied {
                    await recover(device)
                    guard !Task.isCancelled, AVCaptureDevice.authorizationStatus(for: type) == .authorized else {
                        return false
                    }
                }
            }
        }
        return await system.consents(to: permission)
    }
}
