import OhmCore
import SwiftUI

/// Compact horizontal chip strip under the Ask header for 1-tap switching between the Space's other active, waiting,
/// failed, or unread chats, plus a quick New Chat button.
struct OrbitMobileAgentStrip: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var otherSummaries: [AskShellThreadSummary] {
        guard model.canChat, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            let spaceID = model.browser.shownSpace?.id,
            let askStore = model.askStore
        else { return [] }
        let shownID = model.shownChatID
        return askStore.shellStatusSummaries(in: spaceID).filter { $0.id != shownID }
    }

    // MARK: - Body

    var body: some View {
        let summaries = otherSummaries
        if !summaries.isEmpty {
            let transition: AnyTransition = reduceMotion ? .opacity : OhmMotion.inPlaceTransition
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(summaries) { summary in
                        chip(for: summary)
                            .transition(transition)
                    }
                    newChatButton
                }
                .padding(.vertical, 2)
            }
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollClipDisabled()
            .animation(
                OhmMotion.resolved(OhmMotion.tabs, reduceMotion: reduceMotion),
                value: summaries.map(\.id)
            )
            .transition(transition)
        }
    }

    // MARK: - Actions - Subviews

    private func chip(for summary: AskShellThreadSummary) -> some View {
        let title = chatTitle(for: summary)
        let state = summary.lifecycleState
        return Button {
            model.goTo(.chat(summary.id))
        } label: {
            HStack(spacing: 6) {
                statusIndicator(for: state)
                Text(verbatim: title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 160)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: state.title))
    }

    @ViewBuilder
    private func statusIndicator(for state: BrowserAskLifecycleState) -> some View {
        if state.showsSpinner {
            OrbitQuietProgressRing(size: 11)
        } else {
            Circle()
                .fill(state.tone.color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
        }
    }

    private var newChatButton: some View {
        Button("New Chat", systemImage: "plus") {
            model.startNewChat()
        }
        .labelStyle(.iconOnly)
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(width: 32, height: 32)
        .contentShape(.circle)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
    }

    // MARK: - Actions

    private func chatTitle(for summary: AskShellThreadSummary) -> String {
        let trimmed = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "New Chat") : trimmed
    }
}
