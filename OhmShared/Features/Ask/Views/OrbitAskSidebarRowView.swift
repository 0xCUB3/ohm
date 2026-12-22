import SwiftUI

extension BrowserAskLifecycleState.Tone {
    /// Single status ink across chat lists, the toolbar, the Agents popover, and iOS.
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

/// One glyph for a chat's state, sized by the font around it. Only a chat that waits or failed takes a color.
struct OrbitAskStatusMark: View {
    // MARK: - Variables

    let state: BrowserAskLifecycleState

    // MARK: - Body

    var body: some View {
        if state.showsSpinner {
            ProgressView().controlSize(.mini)
        } else if let symbol = state.symbol {
            if state.tone == .warning || state.tone == .danger {
                Image(systemName: symbol).foregroundStyle(state.tone.color)
            } else {
                Image(systemName: symbol)
            }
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
            hostName: host.flatMap { $0.isLocal ? nil : $0.name },
            providerID: providerID,
            providerSymbol: providerSymbol,
            contextLabel: thread.contextLabel,
            status: thread.lifecycleState,
            relativeTime: thread.shortRelativeTime(relativeTo: now),
            isSettled: thread.isSettled
        )
    }
}

/// A chat in a source list: its agent, title and time, then what it works on. A state sits by the
/// time, so every title starts at the same place.
struct OrbitAskSidebarRowContent: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool
    let isSelected: Bool
    var hidesRelativeTime: Bool = false

    private var subtitleText: String? {
        let status = snapshot.status
        let parts = [
            status.surfacesInShellStatus ? status.title : nil,
            snapshot.contextLabel,
            showHost ? snapshot.hostName : nil,
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 8) {
            OrbitProviderIcon(
                providerID: snapshot.providerID, fallbackSymbol: snapshot.providerSymbol, size: 16,
                muted: snapshot.isSettled
            )
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: snapshot.title)
                        .font(.body)
                        .foregroundStyle(snapshot.isSettled ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if !hidesRelativeTime {
                        statusIndicator
                        Text(verbatim: snapshot.relativeTime)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                if let subtitleText {
                    Text(verbatim: subtitleText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Subviews

    @ViewBuilder
    private var statusIndicator: some View {
        if snapshot.status == .unreadDone {
            if !isSelected {
                Circle().fill(Color.accentColor).frame(width: 8, height: 8)
            }
        } else {
            OrbitAskStatusMark(state: snapshot.status)
        }
    }
}
