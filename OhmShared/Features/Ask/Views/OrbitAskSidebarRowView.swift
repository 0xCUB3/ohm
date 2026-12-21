import SwiftUI

extension BrowserAskLifecycleState.Tone {
    /// Single unified status ink across sidebar rows, topbar status pill, Agents popover, and iOS.
    var color: Color {
        switch self {
        case .neutral: .secondary
        case .working: Color.accentColor
        case .warning: Color.orange
        case .danger: Color.red
        case .positive: Color.accentColor
        }
    }
}

/// Single shared status glyph + optional label driven solely by `BrowserAskLifecycleState`.
struct OrbitAskStatusMark: View {
    // MARK: - Variables

    let state: BrowserAskLifecycleState
    var showsLabel: Bool = true
    var labelOverride: String? = nil
    var labelStyle: Color? = nil

    private var toneColor: Color { state.tone.color }
    private var displayLabel: String { labelOverride ?? state.title }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 4) {
            glyph
            if showsLabel, !displayLabel.isEmpty {
                Text(verbatim: displayLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(labelStyle ?? toneColor)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var glyph: some View {
        if state.showsSpinner {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.55)
                .frame(width: 10, height: 10)
        } else if let symbol = state.symbol {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(toneColor)
                .frame(width: 10, height: 10)
        } else if state.showsDot {
            Circle()
                .fill(toneColor)
                .frame(width: 6, height: 6)
                .frame(width: 10, height: 10)
        }
    }
}

/// Lightweight display snapshot rendered by `OrbitAskSidebarRowContent`.
struct OrbitAskSidebarRowSnapshot: Identifiable, Hashable, Sendable {
    // MARK: - Variables

    let id: String
    let title: String
    let hostName: String?
    let providerID: String?
    let providerSymbol: String
    let contextLabel: String?
    let status: BrowserAskLifecycleState
    let relativeTime: String
    let isSettled: Bool

    // MARK: - Initializers

    @MainActor
    static func from(
        thread: BrowserAskThread,
        ask: AskSessionStore,
        now: Date = Date()
    ) -> OrbitAskSidebarRowSnapshot {
        let host = ask.host(of: thread)
        let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerID = thread.providerID ?? thread.turns.last?.providerID
        let providerSymbol = ask.provider(providerID, for: thread.hostDeviceID)?.symbol ?? "cpu"
        return OrbitAskSidebarRowSnapshot(
            id: thread.id.uuidString,
            title: title.isEmpty ? String(localized: "New Thread") : title,
            hostName: host?.name,
            providerID: providerID,
            providerSymbol: providerSymbol,
            contextLabel: thread.contextLabel,
            status: thread.lifecycleState,
            relativeTime: thread.shortRelativeTime(relativeTo: now),
            isSettled: thread.isSettled
        )
    }
}

/// Native two-line sidebar thread row.
struct OrbitAskSidebarRowContent: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool
    let isSelected: Bool
    var isHovered: Bool = false
    var hidesRelativeTime: Bool = false

    private var subtitleText: String? {
        var parts: [String] = []
        if snapshot.status.surfacesInShellStatus, !snapshot.status.title.isEmpty {
            parts.append(snapshot.status.title)
        }
        if let contextLabel = snapshot.contextLabel, !contextLabel.isEmpty {
            parts.append(contextLabel)
        }
        if showHost, let hostName = snapshot.hostName, !hostName.isEmpty {
            parts.append(hostName)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var isMutedSettled: Bool {
        snapshot.isSettled && !isSelected && !isHovered
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                statusIndicator
                if let providerID = snapshot.providerID, !providerID.isEmpty {
                    OrbitProviderIcon(
                        providerID: providerID,
                        fallbackSymbol: snapshot.providerSymbol,
                        size: 12,
                        muted: isMutedSettled
                    )
                }
                Text(verbatim: snapshot.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if !hidesRelativeTime {
                    Text(verbatim: snapshot.relativeTime)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            if let subtitleText {
                HStack(spacing: 4) {
                    Text(verbatim: subtitleText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isMutedSettled ? 0.58 : 1)
    }

    // MARK: - Subviews

    @ViewBuilder
    private var statusIndicator: some View {
        if snapshot.status.showsSpinner {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.55)
                .frame(width: 10, height: 10)
        } else if snapshot.status.showsDot || (snapshot.status == .unreadDone && !isSelected) {
            Circle()
                .fill(snapshot.status.tone.color)
                .frame(width: 6, height: 6)
                .frame(width: 10, height: 10)
        } else if snapshot.status == .failed {
            OrbitAskStatusMark(state: .failed, showsLabel: false)
        }
    }
}
