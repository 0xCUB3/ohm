import OhmCore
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
            OrbitQuietProgressRing(size: 11)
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
    // MARK: - Types

    struct Agent: Identifiable, Hashable, Sendable {
        let id: String
        let symbol: String
    }

    // MARK: - Variables

    let id: String
    let title: String
    let hostName: String?
    let hostSymbol: String?
    let providerID: String?
    let providerSymbol: String
    /// Every agent that answered, the latest last.
    let agents: [Agent]
    let contextLabel: String?
    /// The Space it lives in, where that isn't the one on screen.
    let spaceName: String?
    let spaceSymbol: String?
    /// The folder it works in, rather than on a website.
    let folder: ChatFolder?
    /// What it is doing or came to, for a chat under its folder's heading with nothing else to name.
    let summary: String?
    let isPinned: Bool
    let status: BrowserAskLifecycleState
    let relativeTime: String
    let waitingSince: Date?
    let workingSince: Date?
    let activeSubagentCount: Int
    let totalSubagentCount: Int
    let hasChildPendingApproval: Bool
    let isSettled: Bool

    // MARK: - Initializers

    @MainActor
    static func from(
        thread: BrowserAskThread,
        ask: AskSessionStore,
        space: SpaceModel? = nil,
        group: AskFolderGroup? = nil,
        now: Date = Date()
    ) -> OrbitAskSidebarRowSnapshot {
        let host = ask.host(of: thread)
        let folder =
            group == nil || group?.isSplit == true
            ? thread.workspacePath.map { AskFolder(hostID: thread.hostDeviceID, path: $0) } : nil
        let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerID = thread.providerID ?? thread.turns.last?.providerID
        let providerSymbol = ask.provider(providerID, for: thread.hostDeviceID)?.symbol ?? "cpu"
        let subagents = ask.subagentSummary(for: thread.id)
        let status = ask.effectiveLifecycleState(of: thread)
        var agents: [Agent] = []
        for id in thread.turns.compactMap(\.providerID) + [providerID].compactMap({ $0 }) {
            // Two that look the same, as two Claude accounts do, are one icon.
            let artwork = OrbitProviderArtwork.matching(providerID: id)
            agents.removeAll {
                $0.id == id || artwork != nil && OrbitProviderArtwork.matching(providerID: $0.id) == artwork
            }
            agents.append(Agent(id: id, symbol: ask.provider(id, for: thread.hostDeviceID)?.symbol ?? "cpu"))
        }
        return OrbitAskSidebarRowSnapshot(
            id: thread.id.uuidString,
            title: title.isEmpty ? String(localized: "New Chat") : title,
            hostName: host.flatMap { $0.isLocal ? nil : $0.name },
            hostSymbol: host.flatMap { $0.isLocal ? nil : $0.isReachable ? $0.symbol : "wifi.slash" },
            providerID: providerID,
            providerSymbol: providerSymbol,
            agents: Array(agents.suffix(3)),
            contextLabel: folder.map(ask.name) ?? thread.siteLabel,
            spaceName: space?.settings.name,
            spaceSymbol: space.map { $0.settings.symbol.isEmpty ? "circle.grid.2x2" : $0.settings.symbol },
            folder: folder.map(ask.entry),
            summary: group == nil ? nil : thread.shortLiveSummary,
            isPinned: thread.isPinned,
            status: status,
            relativeTime: thread.shortRelativeTime(relativeTo: now),
            waitingSince: subagents.waitingSince,
            workingSince: thread.runningTurn?.startedAt,
            activeSubagentCount: subagents.activeCount,
            totalSubagentCount: subagents.totalCount,
            hasChildPendingApproval: subagents.hasChildPendingApproval,
            isSettled: status == .settled
        )
    }
}

/// A chat in a source list, in two lines: its title with what it is doing or when it last did something,
/// then what it works on, the Mac it runs on and the agents that answered, or `summary` where the list says
/// what each chat came to. Every row has both lines, so the list keeps one rhythm.
struct OrbitAskSidebarRowContent: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool
    let isSelected: Bool
    var hidesRelativeTime: Bool = false
    var summary: String?
    var onPrefetch: (() -> Void)? = nil

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                if snapshot.isPinned {
                    Image(systemName: "pin").imageScale(.small).foregroundStyle(.secondary).accessibilityLabel("Pinned")
                }
                Text(verbatim: snapshot.title)
                    .font(.body)
                    .foregroundStyle(snapshot.isSettled ? Color.secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                OrbitAskRowTime(snapshot: snapshot, isSelected: isSelected).opacity(hidesRelativeTime ? 0 : 1)
            }
            if let summary {
                Text(verbatim: summary).lineLimit(1).truncationMode(.tail)
            } else {
                OrbitAskRowDetails(snapshot: snapshot, showHost: showHost)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        #if os(macOS)
            .onHover { hovering in
                if hovering { onPrefetch?() }
            }
        #endif
    }
}

/// What a chat is doing, or how long ago it last did something.
struct OrbitAskRowTime: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    var isSelected = false

    // MARK: - Body

    var body: some View {
        HStack(spacing: 4) {
            if snapshot.status == .unreadDone {
                if !isSelected { Circle().fill(Color.accentColor).frame(width: 7, height: 7) }
                Text(verbatim: snapshot.relativeTime).monospacedDigit()
            } else {
                OrbitAskStatusMark(state: snapshot.status)
                if snapshot.status.surfacesInShellStatus {
                    Text(verbatim: snapshot.status.title)
                        .foregroundStyle(
                            isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(snapshot.status.tone.color))
                }
                if snapshot.status == .waiting, let since = snapshot.waitingSince {
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        Text(verbatim: BrowserAskThread.shortElapsed(since: since, relativeTo: context.date))
                            .foregroundStyle(
                                isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(snapshot.status.tone.color)
                            )
                            .monospacedDigit()
                    }
                } else if snapshot.status == .working, let since = snapshot.workingSince {
                    TimelineView(.periodic(from: .now, by: 15)) { context in
                        Text(verbatim: BrowserAskThread.shortElapsed(since: since, relativeTo: context.date))
                            .monospacedDigit()
                    }
                } else {
                    Text(verbatim: snapshot.relativeTime).monospacedDigit()
                }
            }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// What a chat works on, the Mac it runs on when that isn't this one, and the agents that answered.
struct OrbitAskRowDetails: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool

    private var host: (name: String, symbol: String)? {
        guard showHost, let name = snapshot.hostName, let symbol = snapshot.hostSymbol else { return nil }
        return (name, symbol)
    }

    private var subagentBadgeText: String? {
        let active = snapshot.activeSubagentCount
        let total = snapshot.totalSubagentCount
        guard total > 0, active > 0 || snapshot.hasChildPendingApproval || snapshot.status == .waiting else {
            return nil
        }
        if active > 0 && active < total {
            return String(localized: "\(active) of \(total) running")
        }
        let count = active > 0 ? active : total
        return count == 1 ? String(localized: "1 subagent") : String(localized: "\(count) subagents")
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 5) {
            #if os(iOS)
                if let host {
                    Image(systemName: host.symbol).imageScale(.small)
                    Text(verbatim: host.name).lineLimit(1).padding(.trailing, 5)
                }
            #endif
            if let name = snapshot.spaceName, let symbol = snapshot.spaceSymbol {
                Image(systemName: symbol).imageScale(.small)
                Text(verbatim: name).lineLimit(1).layoutPriority(1).padding(.trailing, 5)
            }
            if let context = snapshot.contextLabel, !context.isEmpty {
                if let folder = snapshot.folder {
                    OrbitAskFolderIcon(entry: folder, size: 12).imageScale(.small)
                } else {
                    Image(systemName: "globe").imageScale(.small)
                }
                Text(verbatim: context).lineLimit(1).truncationMode(.middle)
            } else if let summary = snapshot.summary {
                Text(verbatim: summary).lineLimit(1)
            } else if host == nil, snapshot.spaceName == nil, subagentBadgeText == nil {
                Text("No page").foregroundStyle(.tertiary)
            }
            if let badge = subagentBadgeText {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.triangle.branch").imageScale(.small)
                    Text(verbatim: badge).monospacedDigit()
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(
                    snapshot.hasChildPendingApproval
                        ? BrowserAskLifecycleState.Tone.warning.color
                        : Color.secondary
                )
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(.fill.tertiary, in: Capsule())
                .lineLimit(1)
                .fixedSize()
            }
            Spacer(minLength: 6)
            #if os(macOS)
                if let host {
                    Image(systemName: host.symbol).imageScale(.small).help(host.name).accessibilityLabel(host.name)
                }
            #endif
            HStack(spacing: -3) {
                ForEach(snapshot.agents) { agent in
                    OrbitProviderIcon(
                        providerID: agent.id, fallbackSymbol: agent.symbol, size: 13,
                        muted: snapshot.isSettled || agent != snapshot.agents.last)
                }
            }
        }
    }
}
