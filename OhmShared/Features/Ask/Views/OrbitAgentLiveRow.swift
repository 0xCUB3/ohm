import SwiftUI

/// Shared two-line content of a live Ask thread row across Mac popover and mobile Agents sheet.
struct OrbitAgentLiveChatContent: View {
    // MARK: - Variables

    let thread: BrowserAskThread
    let ask: AskSessionStore
    let title: String
    let agentCount: Int
    let iconSize: CGFloat
    let spacing: CGFloat
    let titleSpacing: CGFloat
    let timerFont: Font
    let activityFont: Font
    @AppStorage(AskChatRowStyle.storageKey) private var chatRowStyle = AskChatRowStyle.standard

    // MARK: - Body

    var body: some View {
        HStack(spacing: spacing) {
            OrbitProviderIcon(
                providerID: thread.providerID ?? thread.turns.last?.providerID, size: iconSize,
                monochrome: chatRowStyle.usesMonochromeIcons)
            VStack(alignment: .leading, spacing: titleSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: title)
                        .fontWeight(.medium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    OrbitAgentTimer(
                        turn: thread.turns.last,
                        since: thread.isRunning ? nil : ask.waitingSince(for: thread.id)
                    )
                    .font(timerFont)
                }
                OrbitAgentActivity(
                    thread: thread, state: ask.effectiveLifecycleState(of: thread), agentCount: agentCount,
                    job: ask.awaitedBackgroundTasks(for: thread.id).first?.title, place: ask.place(of: thread)
                )
                .font(activityFont)
            }
        }
    }
}

/// Shared one-line content of a running subagent row across Mac popover and mobile Agents sheet.
struct OrbitAgentLiveSubagentContent: View {
    // MARK: - Variables

    let item: AskSessionStore.AskSubagentItem
    let child: BrowserAskThread?
    let ask: AskSessionStore
    let iconSize: CGFloat
    let spacing: CGFloat
    let timerFont: Font?
    @AppStorage(AskChatRowStyle.storageKey) private var chatRowStyle = AskChatRowStyle.standard

    // MARK: - Body

    var body: some View {
        HStack(spacing: spacing) {
            OrbitProviderIcon(
                providerID: item.providerID, fallbackSymbol: "person.2", size: iconSize,
                monochrome: chatRowStyle.usesMonochromeIcons)
            HStack(spacing: 0) {
                Text(verbatim: OrbitAgentInsight.title(item.title)).foregroundStyle(.primary)
                Text(verbatim: " · \(OrbitAgentInsight.summary(of: item, child: child, in: ask))")
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let timerFont {
                OrbitAgentTimer(since: item.startedAt).font(timerFont)
            } else {
                OrbitAgentTimer(since: item.startedAt)
            }
        }
    }
}
