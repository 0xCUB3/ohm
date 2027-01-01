import OhmCore
import SwiftUI

/// Fixed Agents button designed to sit beside Tabs on both iPhone and iPad.
/// Mirrors Mac status visibility (`needsInput`, `working`, `waiting`, `failed`, `unreadDone`) directly from
/// `AskSessionStore.shellStatusSummaries(in:)`.
struct OrbitMobileAgentsButton: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    var size: CGFloat = 44

    @Environment(\.ohmAccent) private var ohmAccent

    private var isAvailable: Bool {
        OhmAIFeatures.shared.isEnabled && !model.browser.isPrivateBrowsing
    }

    private var isLocked: Bool {
        model.selectedSpaceIsLocked
    }

    private var isSelected: Bool {
        model.isOnAgentsStage || model.showsAgentsBeside
    }

    private var currentSummaries: [AskShellThreadSummary] {
        guard isAvailable, !isLocked, let spaceID = model.browser.shownSpace?.id else { return [] }
        return model.askStore?.shellStatusSummaries(in: spaceID) ?? []
    }

    private var otherSpaceSummaries: [(space: SpaceModel, summaries: [AskShellThreadSummary])] {
        guard isAvailable, let askStore = model.askStore else { return [] }
        let currentSpaceID = model.browser.shownSpace?.id
        return model.browser.spaceModels.compactMap { space in
            guard space.id != currentSpaceID, !model.spaceAccess.isLocked(space) else { return nil }
            let summaries = askStore.shellStatusSummaries(in: space.id)
            return summaries.isEmpty ? nil : (space, summaries)
        }
    }

    private var reachableMacs: [BrowserLinkedDevice] {
        model.pairedMacs.filter(\.isReachable)
    }

    // MARK: - Body

    var body: some View {
        if isAvailable {
            let summaries = currentSummaries
            let state = summaries.first?.lifecycleState
            Button(action: model.showAgents) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: isSelected ? "sparkles.rectangle.stack.fill" : "sparkles")
                        .font(.title2)
                        .foregroundStyle(isSelected ? ohmAccent : .primary)
                        .frame(width: size, height: size)
                        .contentShape(.rect)
                    if let state {
                        statusBadge(for: state)
                            .padding(.top, 7)
                            .padding(.trailing, 7)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isLocked)
            .contextMenu {
                contextMenuContent(currentSummaries: summaries)
            }
            .accessibilityLabel(Text(AgentTerminology.shared.title))
            .accessibilityValue(accessibilityValue(for: state, in: summaries))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func statusBadge(for state: BrowserAskLifecycleState) -> some View {
        let backing = Color(uiColor: OrbitMobileTokens.cardSurface)
        if state.showsSpinner {
            OrbitQuietProgressRing(size: 10)
                .padding(2)
                .background(backing, in: .circle)
        } else {
            Circle()
                .fill(state.tone.color)
                .frame(width: 8, height: 8)
                .overlay {
                    Circle().strokeBorder(backing, lineWidth: 1.5)
                }
        }
    }

    @ViewBuilder
    private func contextMenuContent(currentSummaries: [AskShellThreadSummary]) -> some View {
        Group {
            Button("New Chat", systemImage: "square.and.pencil") {
                model.showAsk(.new, attaching: nil, focus: true)
            }
            .disabled(isLocked)

            if !currentSummaries.isEmpty {
                Section("In This Space") {
                    ForEach(currentSummaries) { summary in
                        Button(
                            chatTitle(for: summary),
                            systemImage: symbol(for: summary.lifecycleState)
                        ) {
                            model.showAsk(.chat(summary.id), attaching: nil, focus: false)
                        }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }

            let others = otherSpaceSummaries
            if !others.isEmpty {
                Section("Other Spaces") {
                    ForEach(others, id: \.space.id) { entry in
                        Button(
                            String(localized: "\(entry.space.settings.name) (\(entry.summaries.count))"),
                            systemImage: OrbitSpacePicker.symbolName(for: entry.space, isLocked: false)
                        ) {
                            if let urgent = entry.summaries.first {
                                model.showAsk(.chat(urgent.id), attaching: nil, focus: false)
                            }
                        }
                    }
                    .labelStyle(.titleAndIcon)
                }
            }

            if !isLocked, !reachableMacs.isEmpty {
                Section {
                    if reachableMacs.count == 1, let mac = reachableMacs.first {
                        Button(
                            String(localized: "View \(mac.name)’s Screen"),
                            systemImage: "display"
                        ) {
                            model.askStore?.takeover.viewScreen(
                                of: mac.id, named: mac.name, in: model.browser.windowID)
                        }
                    } else {
                        Menu("View Screen", systemImage: "display") {
                            OrbitViewScreensMenu(macs: reachableMacs)
                                .labelStyle(.titleAndIcon)
                        }
                        .labelStyle(.titleAndIcon)
                    }
                }
                .labelStyle(.titleAndIcon)
            }
        }
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Actions

    private func chatTitle(for summary: AskShellThreadSummary) -> String {
        let trimmed = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "New Chat") : trimmed
    }

    private func symbol(for state: BrowserAskLifecycleState) -> String {
        if let symbol = state.symbol { return symbol }
        return state.showsSpinner ? "circle.dotted.circle" : "sparkles"
    }

    private func accessibilityValue(
        for state: BrowserAskLifecycleState?, in summaries: [AskShellThreadSummary]
    ) -> Text {
        guard let state else { return Text("") }
        let count = summaries.count { $0.lifecycleState == state }
        return Text(verbatim: state.summaryLabel(count: count))
    }
}
