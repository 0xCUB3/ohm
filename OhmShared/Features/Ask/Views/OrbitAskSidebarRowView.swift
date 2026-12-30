import OhmCore
import SwiftUI

extension BrowserAskLifecycleState.Tone {
    /// Single status ink across chat lists, the toolbar, the Agents popover, and iOS.
    var color: OrbitAskToneStyle { OrbitAskToneStyle(tone: self) }
}

/// A state's ink, which takes the accent the person chose where it is drawn.
struct OrbitAskToneStyle: ShapeStyle {
    // MARK: - Variables

    let tone: BrowserAskLifecycleState.Tone

    // MARK: - Actions

    func resolve(in environment: EnvironmentValues) -> Color {
        switch tone {
        case .neutral: .secondary
        case .working, .positive: environment.ohmAccent
        case .warning: OhmStatusTone.warning.color
        case .danger: OhmStatusTone.danger.color
        }
    }
}

extension BrowserAskLifecycleState {
    /// Whether it stands out from the words around it.
    fileprivate var isAlarming: Bool { tone == .warning || tone == .danger }

    /// Its own color, or a selection's where the accent color lies behind it.
    fileprivate func alarmStyle(on background: BackgroundProminence) -> AnyShapeStyle {
        background == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(tone.color)
    }
}

/// One glyph for a chat's state, sized by the font around it. Only a chat that waits or failed takes a color.
struct OrbitAskStatusMark: View {
    // MARK: - Variables

    let state: BrowserAskLifecycleState
    @Environment(\.backgroundProminence) private var backgroundProminence
    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        if state.showsSpinner {
            // The ring draws in the label color of its appearance, which knows of no selection.
            OrbitQuietProgressRing(size: 11)
                .environment(\.colorScheme, backgroundProminence == .increased ? .dark : colorScheme)
        } else if let symbol = state.symbol {
            if state.isAlarming {
                Image(systemName: symbol).foregroundStyle(state.alarmStyle(on: backgroundProminence))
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
    let hostSymbol: String?
    let providerID: String?
    let providerSymbol: String
    let contextLabel: String?
    /// The Space it lives in, where that isn't the one on screen.
    let spaceName: String?
    let spaceSymbol: String?
    /// The folder it works in, rather than on a website.
    let folder: ChatFolder?
    /// What it is doing or came to, for a chat under its folder's heading with nothing else to name.
    let summary: String?
    /// What it asks the person, while it waits for their answer.
    let question: String?
    let isPinned: Bool
    let status: BrowserAskLifecycleState
    let relativeTime: String
    let waitingSince: Date?
    let workingSince: Date?
    let activeSubagentCount: Int
    let totalSubagentCount: Int
    let hasChildPendingApproval: Bool
    let isSettled: Bool

    /// The state in words, where the chat does or needs something. One that is only unread has its dot.
    var stateTitle: String? {
        question ?? stateName
    }
    private var stateName: String? {
        status != .unreadDone && (status.showsSpinner || status.symbol != nil) ? status.title : nil
    }

    /// When what it is doing now began.
    var busySince: Date? { status == .waiting ? waitingSince : status == .working ? workingSince : nil }

    /// The subagents at work for it, or all it has while it waits on them.
    var subagents: String? {
        let (active, total) = (activeSubagentCount, totalSubagentCount)
        guard total > 0, active > 0 || hasChildPendingApproval || status == .waiting else { return nil }
        if active > 0, active < total { return String(localized: "\(active) of \(total) running") }
        return total == 1 ? String(localized: "1 subagent") : String(localized: "\(total) subagents")
    }

    // MARK: - Initializers

    /// `subagents` and `state` are those of `thread`, for a caller that has them already.
    @MainActor
    static func from(
        thread: BrowserAskThread,
        ask: AskSessionStore,
        space: SpaceModel? = nil,
        group: AskFolderGroup? = nil,
        now: Date = Date(),
        subagents: AskSessionStore.AskSubagentSummary? = nil,
        state: BrowserAskLifecycleState? = nil
    ) -> OrbitAskSidebarRowSnapshot {
        let host = ask.host(of: thread)
        let folder =
            group == nil || group?.isSplit == true
            ? thread.workspacePath.map { AskFolder(hostID: thread.hostDeviceID, path: $0) } : nil
        let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = provider(of: thread, in: ask)
        let subagents = subagents ?? ask.subagentSummary(for: thread.id)
        let status = state ?? ask.effectiveLifecycleState(of: thread, subagents: subagents)
        return OrbitAskSidebarRowSnapshot(
            id: thread.id.uuidString,
            title: title.isEmpty ? String(localized: "New Chat") : title,
            hostName: host.flatMap { $0.isLocal ? nil : $0.name },
            hostSymbol: host.flatMap { $0.isLocal ? nil : $0.isReachable ? $0.symbol : "wifi.slash" },
            providerID: provider.id,
            providerSymbol: provider.symbol,
            contextLabel: folder.map(ask.name) ?? thread.siteLabel,
            spaceName: space?.settings.name,
            spaceSymbol: space.map { $0.settings.symbol.isEmpty ? "circle.grid.2x2" : $0.settings.symbol },
            folder: folder.map(ask.entry),
            summary: group == nil ? nil : thread.shortLiveSummary,
            question: thread.questionPreview,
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

    // MARK: - Actions - Provider

    /// The agent `thread` asks, or would ask next, with its symbol, which may only be known once providers have loaded.
    @MainActor
    static func provider(of thread: BrowserAskThread, in ask: AskSessionStore) -> (id: String?, symbol: String) {
        let id = thread.providerID ?? thread.turns.last?.providerID ?? ask.selection(of: thread).providerID
        let unloaded = AskSessionStore.isOnDeviceOnlyProvider(id) ? "apple.intelligence" : "cpu"
        return (id, ask.provider(id, for: thread.hostDeviceID)?.symbol ?? unloaded)
    }
}

/// A chat in a source list, in two lines, as Mail lists a message. Its title has the first to itself but for how long
/// ago it did something, and the second says what it is doing and where. What the person has to see lies in a gutter
/// before both, so every title starts at the same place.
struct OrbitAskSidebarRowContent: View {
    // MARK: - Static Variables

    #if os(macOS)
        static let titleFont = Font.system(size: 13, weight: .medium)
        private static let detailFont = Font.system(size: 11.5)
        private static let markWidth: CGFloat = 11
    #else
        static let titleFont = Font.subheadline.weight(.medium)
        private static let detailFont = Font.footnote
        private static let markWidth: CGFloat = 13
    #endif
    private static let markSpacing: CGFloat = 6
    /// How far in a title starts.
    static let gutter = markWidth + markSpacing

    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool
    let isSelected: Bool
    var hidesRelativeTime: Bool = false
    /// What the chat came to, for a card that says that instead of where it works.
    var summary: String?
    var onPrefetch: (() -> Void)? = nil
    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.backgroundProminence) private var backgroundProminence

    private var showsUnread: Bool { snapshot.status == .unreadDone && !isSelected }
    /// A card lies under no heading that says it is pinned, and has no other title to line up with.
    private var showsPin: Bool { summary != nil && snapshot.isPinned }
    private var hasGutter: Bool {
        #if os(iOS)
            showsUnread || snapshot.stateTitle != nil || showsPin
        #else
            summary == nil || showsUnread || snapshot.stateTitle != nil || showsPin
        #endif
    }
    private var showsDetailsLine: Bool {
        if summary != nil || snapshot.stateTitle != nil { return true }
        var words = [snapshot.spaceName, snapshot.subagents ?? snapshot.contextLabel ?? snapshot.summary]
        #if os(iOS)
            if showHost, let name = snapshot.hostName { words.append(name) }
        #endif
        if words.compactMap({ $0 }).contains(where: { !$0.isEmpty }) { return true }
        #if os(macOS)
            return showHost && snapshot.hostName != nil && snapshot.hostSymbol != nil
        #else
            return false
        #endif
    }

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Self.markSpacing) {
                if hasGutter { mark.frame(width: Self.markWidth) }
                Text(verbatim: snapshot.title)
                    .font(Self.titleFont)
                    .foregroundStyle(snapshot.isSettled ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !showsDetailsLine {
                    OrbitProviderIcon(
                        providerID: snapshot.providerID, fallbackSymbol: snapshot.providerSymbol, size: 13,
                        muted: snapshot.isSettled)
                }
                OrbitAskRowTime(snapshot: snapshot).opacity(hidesRelativeTime ? 0 : 1)
            }
            if showsDetailsLine {
                OrbitAskRowDetails(snapshot: snapshot, showHost: showHost, summary: summary)
                    .padding(.leading, hasGutter ? Self.gutter : 0)
            }
        }
        .font(Self.detailFont)
        .accessibilityElement(children: .combine)
        #if os(macOS)
            .onHover { hovering in
                if hovering { onPrefetch?() }
            }
        #endif
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var mark: some View {
        if showsUnread {
            Circle()
                .fill(backgroundProminence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(ohmAccent))
                .frame(width: 8, height: 8)
                .accessibilityLabel(snapshot.status.title)
        } else if snapshot.stateTitle != nil {
            // The line below says it.
            OrbitAskStatusMark(state: snapshot.status).foregroundStyle(.secondary).accessibilityHidden(true)
        } else if showsPin {
            Image(systemName: "pin.fill").imageScale(.small).foregroundStyle(.tertiary).accessibilityLabel("Pinned")
        } else {
            Color.clear.frame(height: 0)
        }
    }
}

/// How long a chat has been at it, or how long ago it last did something.
struct OrbitAskRowTime: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot

    // MARK: - Body

    var body: some View {
        Group {
            if let since = snapshot.busySince {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    // It counts its first minute, where "now" would read as a chat that just ended.
                    Text(
                        verbatim: context.date.timeIntervalSince(since) < 60
                            ? AskSessionStore.elapsedClock(since: since, relativeTo: context.date)
                            : BrowserAskThread.shortElapsed(since: since, relativeTo: context.date))
                }
            } else {
                Text(verbatim: snapshot.relativeTime)
            }
        }
        .monospacedDigit()
        .foregroundStyle(Color.primary.opacity(0.68))
        .lineLimit(1)
        .fixedSize()
    }
}

/// What a chat is doing, if anything, and where: its subagents, or its Space and folder or website. The agent it asks
/// and the Mac it runs on, when that isn't this one, end the line.
struct OrbitAskRowDetails: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool
    var summary: String?
    @Environment(\.backgroundProminence) private var backgroundProminence

    private var host: (name: String, symbol: String)? {
        guard showHost, let name = snapshot.hostName, let symbol = snapshot.hostSymbol else { return nil }
        return (name, symbol)
    }

    private var context: String {
        if let summary { return summary }
        var words = [snapshot.spaceName, snapshot.subagents ?? snapshot.contextLabel ?? snapshot.summary]
        #if os(iOS)
            // There is no pointer to ask the symbol with.
            words.append(host?.name)
        #endif
        return words.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 4) {
            if let state = snapshot.stateTitle {
                HStack(spacing: 0) {
                    Text(verbatim: state)
                        .foregroundStyle(
                            snapshot.status.isAlarming
                                ? snapshot.status.alarmStyle(on: backgroundProminence) : AnyShapeStyle(.secondary)
                        )
                        .layoutPriority(1)
                        .accessibilityLabel(
                            snapshot.question == nil ? state : "\(snapshot.status.title), \(state)")
                    if snapshot.question == nil, !context.isEmpty { Text(verbatim: " · \(context)") }
                }
            } else if !context.isEmpty {
                if summary == nil { contextIcon }
                Text(verbatim: context)
            }
            if summary == nil {
                Spacer(minLength: 6)
                if let host {
                    Image(systemName: host.symbol).imageScale(.small).help(host.name).accessibilityLabel(host.name)
                }
                OrbitProviderIcon(
                    providerID: snapshot.providerID, fallbackSymbol: snapshot.providerSymbol, size: 13,
                    muted: snapshot.isSettled)
            }
        }
        .lineLimit(1)
        .foregroundStyle(.secondary)
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var contextIcon: some View {
        if let symbol = snapshot.spaceSymbol {
            Image(systemName: symbol).imageScale(.small)
        } else if let folder = snapshot.folder {
            OrbitAskFolderIcon(entry: folder, size: 12).imageScale(.small)
        } else if snapshot.contextLabel != nil {
            Image(systemName: "globe").imageScale(.small)
        }
    }
}
