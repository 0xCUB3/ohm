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

/// How chat rows in the Agents list arrange their title, status, context, and provider marks.
struct AskChatRowStyle: RawRepresentable, Hashable, Sendable {
    // MARK: - Static Variables

    static let storageKey = "ohm.ask.chatRowStyle"
    static let detailed = Self(
        rawValue: "detailed", title: String(localized: "Detailed"),
        showsTrailingStatus: true, usesMonochromeIcons: false)
    static let compact = Self(
        rawValue: "compact", title: String(localized: "Compact"),
        showsTrailingStatus: false, usesMonochromeIcons: true)
    static let all = [detailed, compact]
    static let standard = detailed

    // MARK: - Variables

    let rawValue: String
    let title: String
    /// Status and time sit on the top right, with context and provider marks below.
    let showsTrailingStatus: Bool
    /// Provider marks draw in monochrome rather than brand color.
    let usesMonochromeIcons: Bool

    // MARK: - Initializers

    private init(rawValue: String, title: String, showsTrailingStatus: Bool, usesMonochromeIcons: Bool) {
        self.rawValue = rawValue
        self.title = title
        self.showsTrailingStatus = showsTrailingStatus
        self.usesMonochromeIcons = usesMonochromeIcons
    }

    init?(rawValue: String) {
        guard let choice = Self.all.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = choice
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
    /// Up to two distinct other providers used by subagents or turns of this chat.
    let secondaryProviderIDs: [String]
    /// Model or provider label used as quiet context on detailed rows with no folder or website.
    let modelLabel: String?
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
    var stateName: String? {
        status != .unreadDone && (status.showsSpinner || status.symbol != nil) ? status.title : nil
    }

    /// When what it is doing now began.
    var busySince: Date? { status == .waiting ? waitingSince : status == .working ? workingSince : nil }

    /// The subagents at work for it, or all it has while it waits on them.
    @MainActor var subagents: String? {
        let (active, total) = (activeSubagentCount, totalSubagentCount)
        guard total > 0, active > 0 || hasChildPendingApproval || status == .waiting else { return nil }
        if active > 0, active < total { return String(localized: "\(active) of \(total) running") }
        return AgentTerminology.shared.subagentCount(total)
    }

    /// Short count shown beside the branch glyph in detailed rows when a chat has delegated work.
    var subagentBadge: String? {
        guard totalSubagentCount > 0 else { return nil }
        if activeSubagentCount > 0, activeSubagentCount < totalSubagentCount {
            return "\(activeSubagentCount)/\(totalSubagentCount)"
        }
        return "+\(totalSubagentCount)"
    }

    /// Spoken and hover summary for the delegated subagent badge.
    @MainActor var subagentBadgeHelp: String {
        if activeSubagentCount > 0, activeSubagentCount < totalSubagentCount {
            return String(localized: "\(activeSubagentCount) of \(totalSubagentCount) running")
        }
        return AgentTerminology.shared.subagentCount(totalSubagentCount)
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
        let secondaryProviders = Self.secondaryProviders(
            primaryID: provider.id, subagentProviders: subagents.providerIDs, turns: thread.turns)
        return OrbitAskSidebarRowSnapshot(
            id: thread.id.uuidString,
            title: title.isEmpty ? String(localized: "New Chat") : title,
            hostName: host.flatMap { $0.isLocal ? nil : $0.name },
            hostSymbol: host.flatMap { $0.isLocal ? nil : $0.isReachable ? $0.symbol : "wifi.slash" },
            providerID: provider.id,
            providerSymbol: provider.symbol,
            secondaryProviderIDs: secondaryProviders,
            modelLabel: Self.modelLabel(of: thread, providerID: provider.id, in: ask),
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

    private static func providerKey(_ id: String?) -> String? {
        guard let id else { return nil }
        return OrbitProviderArtwork.matching(providerID: id)?.assetName ?? id.lowercased()
    }

    @MainActor
    private static func modelLabel(of thread: BrowserAskThread, providerID: String?, in ask: AskSessionStore) -> String?
    {
        if let title = thread.turns.last?.modelTitle ?? thread.activeColdSummary?.lastTurnModelTitle, !title.isEmpty {
            return title
        }
        guard let provider = ask.provider(providerID, for: thread.hostDeviceID) else { return nil }
        if let modelID = thread.modelID, let model = provider.models.first(where: { $0.id == modelID }) {
            return model.title
        }
        return provider.title
    }

    private static func secondaryProviders(
        primaryID: String?, subagentProviders: [String], turns: [BrowserAskTurn]
    ) -> [String] {
        var seen = Set<String>()
        if let primaryKey = providerKey(primaryID) { seen.insert(primaryKey) }
        var result: [String] = []
        for id in subagentProviders + turns.reversed().compactMap(\.providerID) {
            guard let key = providerKey(id), OrbitProviderArtwork.matching(providerID: id) != nil,
                seen.insert(key).inserted
            else { continue }
            result.append(id)
            if result.count == 2 { break }
        }
        return result
    }
}

/// A chat row in the Agents list, supporting the detailed two-line T3 layout and the compact layout.
struct OrbitAskSidebarRowContent: View {
    // MARK: - Static Variables

    #if os(macOS)
        static let titleFont = Font.system(size: 13, weight: .medium)
        private static let detailFont = Font.system(size: 11.5)
        private static let markWidth: CGFloat = 11
        private static let providerIconSize: CGFloat = 14
    #else
        static let titleFont = Font.subheadline.weight(.medium)
        private static let detailFont = Font.footnote
        private static let markWidth: CGFloat = 13
        private static let providerIconSize: CGFloat = 15
    #endif
    private static let markSpacing: CGFloat = 6
    /// How far in a title starts in compact rows.
    static let gutter = markWidth + markSpacing

    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool
    let isSelected: Bool
    var hidesRelativeTime: Bool = false
    /// What the chat came to, for a card that says that instead of where it works.
    var summary: String?
    var onPrefetch: (() -> Void)? = nil
    @AppStorage(AskChatRowStyle.storageKey) private var style = AskChatRowStyle.standard
    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.backgroundProminence) private var backgroundProminence

    private var showsUnread: Bool { snapshot.status == .unreadDone && !isSelected }
    /// A card lies under no heading that says it is pinned, and has no other title to line up with.
    private var showsPin: Bool { summary != nil && snapshot.isPinned }
    private var hasCompactGutter: Bool {
        #if os(iOS)
            showsUnread || snapshot.stateTitle != nil || showsPin
        #else
            summary == nil || showsUnread || snapshot.stateTitle != nil || showsPin
        #endif
    }

    // MARK: - Body

    var body: some View {
        Group {
            if style.showsTrailingStatus {
                detailedBody
            } else {
                compactBody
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

    private var detailedBody: some View {
        let details = OrbitAskDetailedRowFooter(
            snapshot: snapshot, showHost: showHost, summary: summary, iconSize: Self.providerIconSize,
            usesMonochromeIcons: style.usesMonochromeIcons)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: Self.markSpacing) {
                if showsUnread {
                    unreadDot
                } else if showsPin {
                    pinMark
                }
                Text(verbatim: snapshot.title)
                    .font(Self.titleFont)
                    .foregroundStyle(snapshot.isSettled ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                detailedTrailingHeader
                    .fixedSize()
                    .opacity(hidesRelativeTime ? 0 : 1)
            }
            if details.hasContent {
                details
            }
        }
    }

    private var detailedTrailingHeader: some View {
        HStack(spacing: 4) {
            if let stateName = snapshot.stateName {
                OrbitAskStatusMark(state: snapshot.status)
                    .imageScale(.small)
                    .foregroundStyle(
                        snapshot.status.isAlarming
                            ? snapshot.status.alarmStyle(on: backgroundProminence) : AnyShapeStyle(.secondary)
                    )
                    .accessibilityHidden(true)
                Text(verbatim: stateName)
                    .foregroundStyle(
                        snapshot.status.isAlarming
                            ? snapshot.status.alarmStyle(on: backgroundProminence) : AnyShapeStyle(.secondary))
            }
            if snapshot.status != .unreachable {
                OrbitAskRowTime(snapshot: snapshot)
            }
        }
    }

    private var compactBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Self.markSpacing) {
                if hasCompactGutter { compactMark.frame(width: Self.markWidth) }
                Text(verbatim: snapshot.title)
                    .font(Self.titleFont)
                    .foregroundStyle(snapshot.isSettled ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if summary == nil {
                    OrbitProviderIcon(
                        providerID: snapshot.providerID, fallbackSymbol: snapshot.providerSymbol, size: 13,
                        muted: snapshot.isSettled, monochrome: style.usesMonochromeIcons)
                }
                ZStack(alignment: .trailing) {
                    if summary == nil {
                        // Reserve two digits and the longest unit at the current detail font.
                        Text(verbatim: "00mo").monospacedDigit().hidden()
                    }
                    OrbitAskRowTime(snapshot: snapshot)
                }
                .fixedSize()
                .opacity(hidesRelativeTime ? 0 : 1)
            }
            let details = OrbitAskRowDetails(snapshot: snapshot, showHost: showHost, summary: summary)
            if details.hasContent {
                details.padding(.leading, hasCompactGutter ? Self.gutter : 0)
            }
        }
    }

    private var unreadDot: some View {
        Circle()
            .fill(backgroundProminence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(ohmAccent))
            .frame(width: 8, height: 8)
            .accessibilityLabel(snapshot.status.title)
    }

    private var pinMark: some View {
        Image(systemName: "pin.fill").imageScale(.small).foregroundStyle(.tertiary).accessibilityLabel("Pinned")
    }

    @ViewBuilder
    private var compactMark: some View {
        if showsUnread {
            unreadDot
        } else if snapshot.stateTitle != nil {
            // The line below says it.
            OrbitAskStatusMark(state: snapshot.status).foregroundStyle(.secondary).accessibilityHidden(true)
        } else if showsPin {
            pinMark
        } else {
            Color.clear.frame(height: 0)
        }
    }
}

/// Second line of a detailed row: folder, site, Space, or question on the left; subagents, host, and providers on the
/// right.
private struct OrbitAskDetailedRowFooter: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool
    let summary: String?
    let iconSize: CGFloat
    let usesMonochromeIcons: Bool
    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.backgroundProminence) private var backgroundProminence

    var hasContent: Bool {
        summary == nil || snapshot.question != nil || !context.isEmpty
    }

    private var host: (name: String, symbol: String)? {
        guard summary == nil, showHost, let name = snapshot.hostName, let symbol = snapshot.hostSymbol else {
            return nil
        }
        return (name, symbol)
    }

    private var context: String {
        if let summary { return summary }
        var words = [snapshot.spaceName, snapshot.contextLabel ?? snapshot.summary]
        if words.allSatisfy({ $0 == nil || $0?.isEmpty == true }), let model = snapshot.modelLabel {
            words = [model]
        }
        #if os(iOS)
            // There is no pointer to ask the symbol with.
            words.append(host?.name)
        #endif
        return words.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var subagentBadgeStyle: AnyShapeStyle {
        if snapshot.hasChildPendingApproval {
            return backgroundProminence == .increased
                ? AnyShapeStyle(.primary) : AnyShapeStyle(OhmStatusTone.warning.color)
        }
        if snapshot.activeSubagentCount > 0 {
            return backgroundProminence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(ohmAccent)
        }
        return AnyShapeStyle(.secondary)
    }

    // MARK: - Body

    var body: some View {
        let context = self.context
        HStack(spacing: 6) {
            if let question = snapshot.question {
                Text(verbatim: question)
                    .foregroundStyle(snapshot.status.alarmStyle(on: backgroundProminence))
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if !context.isEmpty {
                HStack(spacing: 5) {
                    if summary == nil { contextIcon }
                    Text(verbatim: context)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if summary == nil {
                HStack(spacing: 6) {
                    if let badge = snapshot.subagentBadge {
                        HStack(spacing: 2) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 10, weight: .medium))
                            Text(verbatim: badge).monospacedDigit()
                        }
                        .foregroundStyle(subagentBadgeStyle)
                        .help(snapshot.subagentBadgeHelp)
                        .accessibilityLabel(snapshot.subagentBadgeHelp)
                    }
                    if let host {
                        Image(systemName: host.symbol)
                            .imageScale(.small)
                            .foregroundStyle(.secondary)
                            .help(host.name)
                            .accessibilityLabel(host.name)
                    }
                    OrbitAskProviderStack(
                        primaryID: snapshot.providerID, fallbackSymbol: snapshot.providerSymbol,
                        secondaryIDs: snapshot.secondaryProviderIDs, size: iconSize,
                        muted: snapshot.isSettled, monochrome: usesMonochromeIcons)
                }
                .fixedSize()
            }
        }
        .lineLimit(1)
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var contextIcon: some View {
        if let symbol = snapshot.spaceSymbol {
            Image(systemName: symbol).imageScale(.small)
        } else if let folder = snapshot.folder {
            OrbitAskFolderIcon(entry: folder, size: 13)
        } else if snapshot.contextLabel != nil {
            Image(systemName: "globe").imageScale(.small)
        }
    }
}

/// Primary provider mark at the trailing edge, with up to two muted secondary provider marks peeking cleanly behind it.
private struct OrbitAskProviderStack: View {
    // MARK: - Static Variables

    private static let overlap: CGFloat = 4

    // MARK: - Variables

    let primaryID: String?
    let fallbackSymbol: String
    let secondaryIDs: [String]
    let size: CGFloat
    let muted: Bool
    let monochrome: Bool

    // MARK: - Body

    var body: some View {
        if secondaryIDs.isEmpty {
            OrbitProviderIcon(
                providerID: primaryID, fallbackSymbol: fallbackSymbol, size: size,
                muted: muted, monochrome: monochrome)
        } else {
            let secondarySize = max(11, size - 1)
            let cutoutDiameter = size + 4
            let cutoutInset = cutoutDiameter - Self.overlap - 2
            HStack(spacing: -Self.overlap) {
                ForEach(Array(secondaryIDs.reversed().enumerated()), id: \.offset) { _, id in
                    OrbitProviderIcon(providerID: id, size: secondarySize, muted: true, monochrome: true)
                        .opacity(0.45)
                        .mask {
                            Rectangle()
                                .overlay(alignment: .trailing) {
                                    Circle()
                                        .frame(width: cutoutDiameter, height: cutoutDiameter)
                                        .padding(.trailing, -cutoutInset)
                                        .blendMode(.destinationOut)
                                }
                                .compositingGroup()
                        }
                }
                OrbitProviderIcon(
                    providerID: primaryID, fallbackSymbol: fallbackSymbol, size: size,
                    muted: muted, monochrome: monochrome)
            }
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
    }
}

/// What a chat is doing and where, with the remote Mac at the end of the line.
struct OrbitAskRowDetails: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let showHost: Bool
    var summary: String?
    @Environment(\.backgroundProminence) private var backgroundProminence

    var hasContent: Bool { snapshot.stateTitle != nil || host != nil || !context.isEmpty }

    private var host: (name: String, symbol: String)? {
        guard summary == nil, showHost, let name = snapshot.hostName, let symbol = snapshot.hostSymbol else {
            return nil
        }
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
        let context = self.context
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
            if let host {
                Spacer(minLength: 6)
                Image(systemName: host.symbol).imageScale(.small).help(host.name).accessibilityLabel(host.name)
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
