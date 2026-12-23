import AppKit
import SwiftUI

/// Offers to make Ohm the default browser in a line of its own, as Safari does, and shows nothing once it is.
struct BrowserDefaultBrowserRow: View {
    // MARK: - Variables

    @State private var isDefault = (try? BrowserPlatformDefaultBrowserSystem.checkStatus()) ?? false

    var body: some View {
        Group {
            if !isDefault {
                HStack {
                    Text("Ohm is not your default web browser.")
                    Button("Set Default…") {
                        Task {
                            // macOS asks the person itself. Declining changes nothing.
                            try? await BrowserPlatformDefaultBrowserSystem.requestDefault()
                            refresh()
                        }
                    }
                    .accessibilityIdentifier(DefaultBrowserRequest.direct.accessibilityIdentifier)
                }
                .padding(.top, OrbitSettingsMetrics.margin)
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
