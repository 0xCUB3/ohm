import SwiftUI

/// What sits above a chat that another one gave its task, or that was asked beside one: the way back to that one, how
/// the chat stands, who answers in it and where it works. A fork stands by itself, and only says where it came from.
struct OrbitAskParentBar: View {
    // MARK: - Types

    /// How much of the chat a bar tells, as its room allows.
    private enum Detail: Comparable { case state, model, host, branch }

    // MARK: - Variables

    let ask: AskSessionStore
    let chatID: UUID
    let margin: CGFloat
    /// Whether it leads back, where nothing else does.
    var showsParent = true
    let open: (BrowserAskThread) -> Void

    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        if let chat = ask.threadMetadata(chatID), let origin = ask.origin(of: chat) {
            VStack(spacing: 0) {
                Group {
                    if chat.isFork {
                        source(origin).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            line(of: chat, from: origin, telling: .branch)
                            line(of: chat, from: origin, telling: .host)
                            line(of: chat, from: origin, telling: .model)
                            line(of: chat, from: origin, telling: .state)
                        }
                    }
                }
                .font(.orbitAsk(12, iOS: .footnote))
                .lineLimit(1)
                .padding(.horizontal, margin)
                .frame(minHeight: OrbitAskStepMetrics.rowHeight + 4)
                Divider()
            }
        }
    }

    // MARK: - Actions - Subviews

    private func line(
        of chat: BrowserAskThread, from origin: (chat: BrowserAskThread?, title: String?), telling detail: Detail
    ) -> some View {
        HStack(spacing: 10) {
            if showsParent {
                back(to: origin).frame(minWidth: 96, idealWidth: 96, maxWidth: .infinity, alignment: .leading)
            }
            details(of: chat, telling: detail).foregroundStyle(.secondary).fixedSize()
            if !showsParent { Spacer(minLength: 0) }
            if chat.isRunning || ask.canCancelPendingWork(in: chat) {
                Button("Stop") { ask.cancelSubagent(childThreadID: chat.id) }
                    .buttonStyle(OrbitAskWaitingActionStyle(isPrimary: true))
                    .accessibilityIdentifier("orbit-ask-parent-stop")
            }
        }
    }

    @ViewBuilder
    private func back(to origin: (chat: BrowserAskThread?, title: String?)) -> some View {
        if let parent = origin.chat {
            link(to: parent, symbol: "chevron.left", title: parent.title)
                .help("Back to “\(parent.title)”")
                .accessibilityLabel("Back to “\(parent.title)”")
        } else {
            missing(origin.title)
        }
    }

    /// The chat a fork was made of.
    @ViewBuilder
    private func source(_ origin: (chat: BrowserAskThread?, title: String?)) -> some View {
        if let source = origin.chat {
            let title = String(localized: "Forked from \(source.title)")
            link(to: source, symbol: "arrow.triangle.branch", title: title).help("Open “\(source.title)”")
        } else {
            missing(origin.title.map { String(localized: "Forked from \($0)") })
        }
    }

    private func missing(_ title: String?) -> some View {
        Text(title ?? String(localized: "Original chat unavailable"))
            .foregroundStyle(.tertiary)
            .help("Original chat unavailable")
    }

    private func link(to chat: BrowserAskThread, symbol: String, title: String) -> some View {
        Button {
            open(chat)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).imageScale(.small).fontWeight(.semibold)
                Text(verbatim: title)
            }
            .padding(.horizontal, 8)
            .frame(height: OrbitAskStepMetrics.rowHeight)
            .background(
                isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6)
            )
            .contentShape(Rectangle().inset(by: OrbitAskStepMetrics.touchInset))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .onHover { isHovered = $0 }
        .accessibilityIdentifier("orbit-ask-parent-chat")
    }

    private func details(of chat: BrowserAskThread, telling detail: Detail) -> some View {
        let state = ask.effectiveLifecycleState(of: chat)
        // Once it was read, a chat no longer says how it ended.
        let isKnown = state.surfacesInShellStatus || state == .unreachable
        return HStack(spacing: 10) {
            HStack(spacing: 4) {
                if isKnown { OrbitAskStatusMark(state: state).imageScale(.small).accessibilityHidden(true) }
                Text(verbatim: isKnown ? state.title : ask.standing(of: chat).state.title)
            }
            if detail >= .model, let model = ask.modelTitle(of: chat) {
                HStack(spacing: 4) {
                    OrbitProviderIcon(providerID: chat.providerID ?? chat.turns.last?.providerID, size: 12)
                        .accessibilityHidden(true)
                    Text(verbatim: model)
                }
            }
            if detail >= .host, let host = ask.host(of: chat), !host.isLocal {
                badge(host.name, symbol: host.isReachable ? host.symbol : "wifi.slash")
            }
            if detail == .branch, let branch = chat.delegatedBranch {
                badge(branch, symbol: "arrow.triangle.branch").help(chat.delegatedWorktreePath ?? branch)
            }
        }
    }

    private func badge(_ text: String, symbol: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).imageScale(.small)
            Text(verbatim: text)
        }
    }
}
