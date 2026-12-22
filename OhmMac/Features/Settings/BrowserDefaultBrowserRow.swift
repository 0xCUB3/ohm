import AppKit
import SwiftUI

/// Offers to make Ohm the default browser, and shows nothing once it is.
struct BrowserDefaultBrowserRow: View {
    // MARK: - Variables

    @State private var isDefault = (try? BrowserPlatformDefaultBrowserSystem.checkStatus()) ?? false

    var body: some View {
        Group {
            if !isDefault {
                OrbitSettingsRow("Default web browser") {
                    Button("Make Ohm Default…") {
                        Task {
                            // macOS asks the person itself. Declining changes nothing.
                            try? await BrowserPlatformDefaultBrowserSystem.requestDefault()
                            refresh()
                        }
                    }
                    .accessibilityIdentifier(DefaultBrowserRequest.direct.accessibilityIdentifier)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    // MARK: - Actions - Status

    private func refresh() {
        isDefault = (try? BrowserPlatformDefaultBrowserSystem.checkStatus()) ?? false
    }
}
