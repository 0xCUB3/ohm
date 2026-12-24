import SwiftUI

/// What sits above a chat another one gave its task: the way back to that one, and who answers here and where.
struct OrbitAskParentBar: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let chat: BrowserAskThread
    let parent: BrowserAskThread
    let back: () -> Void

    @State private var isHovered = false

    private var model: String? {
        let (providerID, modelID, _) = ask.selection(of: chat)
        let provider = ask.provider(providerID, for: chat.hostDeviceID)
        return provider?.models.first { $0.id == modelID }?.title ?? provider?.title ?? chat.turns.last?.modelTitle
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: back) {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left").imageScale(.small).fontWeight(.semibold)
                        Text(verbatim: parent.title).truncationMode(.tail)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: OrbitTokens.controlCornerRadius)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .help("Back to “\(parent.title)”")
                .accessibilityLabel("Back to “\(parent.title)”")
                .accessibilityIdentifier("orbit-ask-parent-chat")
                .layoutPriority(1)
                Spacer(minLength: 0)
                details
            }
            .font(.system(size: 12))
            .lineLimit(1)
            .padding(.leading, OrbitTokens.inset - 8)
            .padding(.trailing, OrbitTokens.inset)
            .frame(height: 32)
            Divider()
        }
    }

    // MARK: - Actions - Subviews

    private var details: some View {
        HStack(spacing: 10) {
            if let branch = chat.delegatedBranch {
                detail(branch, symbol: "arrow.triangle.branch").truncationMode(.middle)
                    .help(chat.delegatedWorktreePath ?? branch)
            }
            if let host = ask.host(of: chat), !host.isLocal {
                detail(host.name, symbol: host.isReachable ? host.symbol : "wifi.slash")
            }
            HStack(spacing: 4) {
                OrbitProviderIcon(providerID: chat.providerID, size: 13, muted: true)
                if let model { Text(verbatim: model) }
            }
        }
        .foregroundStyle(.secondary)
    }

    private func detail(_ text: String, symbol: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).imageScale(.small)
            Text(verbatim: text)
        }
    }
}
