import SwiftUI

/// Subtle, native update indicator for both the vertical sidebar footer (circular button, like Downloads) and the
/// horizontal toolbar (compact Liquid Glass capsule). Stays hidden until Sparkle finds or stages an update.
struct OrbitSoftwareUpdateButton: View {
    // MARK: - Types

    enum Style: Equatable {
        case sidebar
        case toolbar
    }

    // MARK: - Variables

    let style: Style
    var arrowEdge: Edge = .bottom

    @Environment(BrowserSoftwareUpdateService.self) private var softwareUpdates: BrowserSoftwareUpdateService?
    @State private var isPresented = false

    var isShown: Bool { softwareUpdates?.showsIndicator == true }

    // MARK: - Body

    var body: some View {
        if let softwareUpdates, softwareUpdates.showsIndicator {
            Button {
                isPresented.toggle()
            } label: {
                buttonLabel(for: softwareUpdates.status)
            }
            .help(helpText(for: softwareUpdates.status))
            .accessibilityLabel(helpText(for: softwareUpdates.status))
            .accessibilityIdentifier("orbit-software-update-button")
            .ohmPopover(isPresented: $isPresented, arrowEdge: arrowEdge) {
                popover(for: softwareUpdates)
            }
        }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    func popover(for softwareUpdates: BrowserSoftwareUpdateService) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(popoverTitle(for: softwareUpdates.status))
                        .font(.system(size: 13, weight: .semibold))
                    if let subtitle = popoverSubtitle(for: softwareUpdates.status) {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            switch softwareUpdates.status {
            case .available(_, _, let notesSummary):
                if let notesSummary, !notesSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(notesSummary)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                HStack {
                    Spacer(minLength: 0)
                    Button("Update Now") {
                        isPresented = false
                        softwareUpdates.installAvailableUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

            case .downloading(_, let fraction):
                if let fraction {
                    ProgressView(value: min(max(fraction, 0), 1))
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }

            case .readyToInstall:
                Text("Ohm will relaunch and restore your open tabs.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer(minLength: 0)
                    Button("Restart to Update") {
                        isPresented = false
                        softwareUpdates.restartToInstall()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

            case .idle, .checking, .upToDate, .failed:
                EmptyView()
            }
        }
        .padding(14)
        .frame(width: 260, alignment: .leading)
    }

    @ViewBuilder
    private func buttonLabel(for status: BrowserSoftwareUpdateService.Status) -> some View {
        switch style {
        case .sidebar:
            Label {
                Text(shortTitle(for: status))
            } icon: {
                iconView(for: status)
            }
            .labelStyle(.iconOnly)

        case .toolbar:
            Label {
                Text(shortTitle(for: status))
            } icon: {
                iconView(for: status)
            }
            .labelStyle(.titleAndIcon)
        }
    }

    @ViewBuilder
    private func iconView(for status: BrowserSoftwareUpdateService.Status) -> some View {
        switch status {
        case .downloading(_, let fraction):
            ZStack {
                Image(systemName: "arrow.up")
                    .font(.system(size: 8.5, weight: .semibold))
                Circle().stroke(.quaternary, lineWidth: 1.5)
                Circle()
                    .trim(from: 0, to: min(max(fraction ?? 0.25, 0.08), 1))
                    .stroke(.tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 15, height: 15)

        case .available, .readyToInstall:
            Image(systemName: "arrow.up.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.tint)

        case .idle, .checking, .upToDate, .failed:
            Image(systemName: "arrow.up.circle")
                .font(.system(size: 14, weight: .medium))
        }
    }

    private func shortTitle(for status: BrowserSoftwareUpdateService.Status) -> LocalizedStringKey {
        switch status {
        case .available: "Update"
        case .downloading: "Updating…"
        case .readyToInstall: "Restart to Update"
        case .idle, .checking, .upToDate, .failed: "Update"
        }
    }

    private func helpText(for status: BrowserSoftwareUpdateService.Status) -> String {
        switch status {
        case .available(let version, _, _): String(localized: "Update available: Ohm \(version)")
        case .downloading(let version, _): String(localized: "Downloading Ohm \(version)…")
        case .readyToInstall(let version): String(localized: "Restart to update to Ohm \(version)")
        case .idle, .checking, .upToDate, .failed: String(localized: "Check for Updates")
        }
    }

    private func popoverTitle(for status: BrowserSoftwareUpdateService.Status) -> String {
        switch status {
        case .available(let version, _, _): String(localized: "Ohm \(version) Available")
        case .downloading(let version, _): String(localized: "Downloading Ohm \(version)…")
        case .readyToInstall(let version): String(localized: "Ohm \(version) Ready")
        case .idle, .checking, .upToDate, .failed: String(localized: "Software Update")
        }
    }

    private func popoverSubtitle(for status: BrowserSoftwareUpdateService.Status) -> String? {
        switch status {
        case .available(_, let build, _):
            guard let build, !build.isEmpty else { return String(localized: "Ready to download and install") }
            return String(localized: "Build \(build)")
        case .downloading(_, let fraction):
            guard let fraction else { return String(localized: "Preparing update…") }
            return "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
        case .readyToInstall:
            return String(localized: "Downloaded and ready")
        case .idle, .checking, .upToDate, .failed:
            return nil
        }
    }
}
