import SwiftUI

/// One consistent look for every system permission row across Settings, Voice,
/// Activity Watcher and Devices. Shows a warning only when a permission was
/// denied or restricted; everything else stays calm and secondary.
struct OrbitPermissionStatusRow: View {
    // MARK: - Variables

    let permission: BrowserSystemPermission
    var detail: String? = nil
    var showsSummary = false
    @State private var monitor = BrowserSystemPermissionMonitor.shared

    private var status: BrowserSystemPermissionStatus { monitor.status(of: permission) }
    private var needsAttention: Bool { status == .denied || status == .restricted }

    // MARK: - Body

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: permission.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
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
                        #if os(macOS)
                            .lineLimit(2)
                        #endif
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 10)
            statusControl
        }
        .accessibilityElement(children: .combine)
        .onAppear { monitor.startObserving() }
        .onDisappear { monitor.stopObserving() }
    }

    @ViewBuilder
    private var statusControl: some View {
        HStack(spacing: 8) {
            if needsAttention {
                Label {
                    Text(verbatim: status.title)
                } icon: {
                    Image(systemName: status.symbol)
                        .foregroundStyle(status.tone.color)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            } else if status.isAllowed {
                Label {
                    Text(verbatim: status.title)
                } icon: {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            } else {
                Text(verbatim: status.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !status.isAllowed {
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
            return String(localized: "Open Settings…")
        #else
            return String(localized: "Open Settings")
        #endif
    }
}

/// The single place in Settings that shows every system permission's true live state,
/// grouped with items needing attention first and calm rows for everything else.
struct OrbitSystemPermissionsSection: View {
    // MARK: - Variables

    @State private var monitor = BrowserSystemPermissionMonitor.shared

    private var needsAttention: [BrowserSystemPermission] {
        BrowserSystemPermission.allForCurrentPlatform.filter {
            let state = monitor.status(of: $0)
            return state == .denied || state == .restricted
        }
    }

    private var otherPermissions: [BrowserSystemPermission] {
        BrowserSystemPermission.allForCurrentPlatform.filter {
            let state = monitor.status(of: $0)
            return state == .notAsked || state == .managedBySystem
        }
    }

    private var allowedPermissions: [BrowserSystemPermission] {
        BrowserSystemPermission.allForCurrentPlatform.filter {
            monitor.status(of: $0).isAllowed
        }
    }

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 6) {
                VStack(spacing: 0) {
                    let ordered = needsAttention + otherPermissions + allowedPermissions
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { index, permission in
                        if index > 0 { Divider().padding(.leading, 36) }
                        OrbitPermissionStatusRow(permission: permission, showsSummary: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                    }
                }
                .orbitSettingsBorder()
                Text("Updates automatically when you change a permission in System Settings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .onAppear { monitor.startObserving() }
            .onDisappear { monitor.stopObserving() }
        #else
            if !needsAttention.isEmpty {
                Section("Needs Attention") {
                    ForEach(needsAttention) { OrbitPermissionStatusRow(permission: $0, showsSummary: true) }
                }
            }
            Section {
                ForEach(otherPermissions + allowedPermissions) {
                    OrbitPermissionStatusRow(permission: $0, showsSummary: true)
                }
            } header: {
                Text(needsAttention.isEmpty ? "Permissions" : "Other Permissions")
            } footer: {
                Text("Updates automatically when you change a permission in Settings.")
            }
            .onAppear { monitor.startObserving() }
            .onDisappear { monitor.stopObserving() }
        #endif
    }
}
