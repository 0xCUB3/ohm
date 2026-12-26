import AppKit
import SwiftUI

/// Offers to make Ohm the default browser in a line of its own, as Safari does, and shows nothing once it is.
struct BrowserDefaultBrowserRow: View {
    // MARK: - Variables

    @State private var isDefault = (try? BrowserPlatformDefaultBrowserSystem.checkStatus()) ?? false
    @State private var failure: String?

    var body: some View {
        Group {
            if !isDefault {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Ohm is not your default web browser.")
                        Button("Set Default…", action: requestDefault)
                            .accessibilityIdentifier(DefaultBrowserRequest.direct.accessibilityIdentifier)
                    }
                    if let failure {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            OrbitSettingsCaption(Text(verbatim: failure), isError: true)
                            Button("Open Desktop & Dock Settings", action: openDesktopSettings)
                                .controlSize(.small)
                        }
                    }
                }
                .padding(.top, OrbitSettingsMetrics.margin)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    // MARK: - Actions - Status

    private func requestDefault() {
        failure = nil
        Task {
            do {
                // macOS asks the person itself. Declining changes nothing.
                try await BrowserPlatformDefaultBrowserSystem.requestDefault()
            } catch {
                failure = String(
                    localized: "Couldn’t change the default browser. \(error.localizedDescription)"
                )
            }
            refresh()
        }
    }

    private func openDesktopSettings() {
        guard let url = BrowserSystemSettingsPage.defaultBrowser else { return }
        NSWorkspace.shared.open(url)
    }

    private func refresh() {
        isDefault = (try? BrowserPlatformDefaultBrowserSystem.checkStatus()) ?? false
        if isDefault { failure = nil }
    }
}
