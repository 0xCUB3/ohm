import SwiftUI

/// One consistent look for every system permission row across Settings, Voice,
/// Activity Watcher, Command Line and Devices.
struct OrbitPermissionStatusRow: View {
    // MARK: - Variables

    let permission: BrowserSystemPermission
    var detail: String? = nil
    var showsSummary = false
    @State private var monitor = BrowserSystemPermissionMonitor.shared

    private var status: BrowserSystemPermissionStatus { monitor.status(of: permission) }

    // MARK: - Body

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: permission.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: permission.title)
                if let detail {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if showsSummary {
                    Text(verbatim: permission.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            statusControl
        }
        .onAppear { monitor.startObserving() }
        .onDisappear { monitor.stopObserving() }
    }

    @ViewBuilder
    private var statusControl: some View {
        HStack(spacing: 6) {
            Image(systemName: status.symbol)
                .foregroundStyle(status.tone.color)
                .accessibilityHidden(true)
            if status.isAllowed {
                Text(verbatim: status.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: status.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(actionTitle) {
                    Task { await monitor.request(permission) }
                }
                #if os(macOS)
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                #else
                    .font(.callout)
                #endif
            }
        }
    }

    private var actionTitle: String {
        if status.canAskInSystemPrompt {
            return String(localized: "Allow")
        }
        #if os(macOS)
            return String(localized: "Open System Settings")
        #else
            return String(localized: "Open Settings")
        #endif
    }
}

/// The single place in Settings that shows every system permission's true live state.
struct OrbitSystemPermissionsSection: View {
    // MARK: - Variables

    @State private var monitor = BrowserSystemPermissionMonitor.shared

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(BrowserSystemPermission.allForCurrentPlatform) { permission in
                    OrbitPermissionStatusRow(permission: permission, showsSummary: true)
                }
            }
            .onAppear { monitor.startObserving() }
            .onDisappear { monitor.stopObserving() }
        #else
            Section {
                ForEach(BrowserSystemPermission.allForCurrentPlatform) { permission in
                    OrbitPermissionStatusRow(permission: permission, showsSummary: true)
                }
            } header: {
                Text("Permissions")
            } footer: {
                Text("Updates automatically when you change a permission in Settings.")
            }
            .onAppear { monitor.startObserving() }
            .onDisappear { monitor.stopObserving() }
        #endif
    }
}
