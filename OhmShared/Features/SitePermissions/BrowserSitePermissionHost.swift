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
            .onChange(of: page.corePage.id, initial: true) {
                detach()
                attached = page.sitePermissionRequests
                attached?.attachHost(host)
            }
            .onDisappear(perform: detach)
            .onChange(of: page.sitePermissionRequests.current?.id, initial: true) { ask() }
    }

    // MARK: - Actions - Asking

    private func detach() {
        attached?.detachHost(host)
        attached = nil
        asking?.close()
        asking = nil
    }

    private func ask() {
        asking?.close()
        asking = nil
        let requests = page.sitePermissionRequests
        guard let request = requests.current, let window = page.pageEngine.nativeView.window else { return }
        let alert = BrowserSitePermissionAlert(request)
        asking = alert
        alert.show(on: window) { requests.resolve(request.id, response: $0) }
    }
}
