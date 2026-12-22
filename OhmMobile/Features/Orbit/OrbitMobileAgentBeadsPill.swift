import SwiftUI

/// Borderless-safe mobile agent beads living inside iPad Topbar / Sidebar footer and iPhone bottom capsule.
/// Renders zero pixels when idle (`running + blocked == 0`).
struct OrbitMobileAgentBeadsPill: View {
    let model: MobileBrowserRootModel
    let onPresentAgents: () -> Void

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var isBlocked: Bool {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked
    }

    private var liveThreads: [BrowserAskThread] {
        Self.liveThreads(ohm: ohm, core: model.browser.core, spaceAccess: model.spaceAccess, isBlocked: isBlocked)
    }

    var body: some View {
        let threads = liveThreads
        if !isBlocked, !threads.isEmpty {
            Button(action: onPresentAgents) {
                HStack(spacing: 4) {
                    ForEach(Array(threads.prefix(4))) { thread in
                        if thread.pendingApproval != nil {
                            ZStack {
                                Circle()
                                    .fill(OhmStatusTone.danger.color)
                                    .frame(width: 10, height: 10)
                                Image(systemName: "exclamationmark")
                                    .font(.system(size: 6.5, weight: .heavy))
                                    .foregroundStyle(.white)
                            }
                        } else {
                            Circle()
                                .fill(OhmStatusTone.warning.color)
                                .frame(width: 7, height: 7)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(.fill.tertiary, in: Capsule())
                .contentShape(Capsule().inset(by: -9))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                threads.count == 1
                    ? Text("1 active agent")
                    : Text("\(threads.count) active agents")
            )
        }
    }

    @MainActor
    fileprivate static func liveThreads(
        ohm: OhmIntelligenceHost?,
        core: OhmKernel,
        spaceAccess: BrowserSpaceAccessController,
        isBlocked: Bool
    ) -> [BrowserAskThread] {
        guard !isBlocked, let ask = ohm?.intelligence?.ask else { return [] }
        let locked = spaceAccess.lockedSpaceIDs
        return ask.visibleThreads(
            isSpaceLocked: { locked.contains($0) },
            spaceIDForTab: { core.state.spaceID(forTab: $0) }
        )
        .filter { $0.pendingApproval != nil || $0.isRunning }
        .sorted { lhs, rhs in
            let lp = lhs.pendingApproval != nil ? 1 : 0
            let rp = rhs.pendingApproval != nil ? 1 : 0
            if lp != rp { return lp > rp }
            return lhs.updatedAt > rhs.updatedAt
        }
    }
}

/// Shell-hosted sheet listing active agent threads and inline approvals.
/// Supports medium and large detents so the keyboard never dismisses it mid-typing on iPhone.
struct OrbitMobileAgentsSheet: View {
    let model: MobileBrowserRootModel

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }

    private var isBlocked: Bool {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked
    }

    private var liveThreads: [BrowserAskThread] {
        OrbitMobileAgentBeadsPill.liveThreads(
            ohm: ohm, core: model.browser.core, spaceAccess: model.spaceAccess, isBlocked: isBlocked)
    }

    var body: some View {
        NavigationStack {
            Group {
                let threads = liveThreads
                if threads.isEmpty {
                    ContentUnavailableView("All Done", systemImage: "checkmark.circle")
                } else {
                    List {
                        ForEach(threads.filter(model.offers)) { thread in
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    model.openChat(thread)
                                    model.openAskTab()
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: thread.title)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        if thread.pendingApproval == nil {
                                            Text(verbatim: thread.shortLiveSummary)
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if let approval = thread.pendingApproval, let ask {
                                    OrbitAskApprovalView(
                                        approval: approval,
                                        isRemoteHost: true,
                                        isResolving: ask.resolvingApprovalIDs.contains(approval.id),
                                        errorMessage: ask.approvalErrorsByID[approval.id],
                                        pendingApprovalCount: thread.turns.last?.pendingApprovals.count ?? 0,
                                        answer: { allowed, chosenPath in
                                            guard !isBlocked else { return }
                                            ask.answer(
                                                approval.id,
                                                allowed: allowed,
                                                chosenWorkspacePath: chosenPath
                                            )
                                        }
                                    )
                                    .id(approval.id)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        elsewhere(threads)
                    }
                }
            }
            .navigationTitle("Agents")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open Ask", action: model.openAskTab)
                        .disabled(isBlocked)
                }
            }
        }
    }

    /// Where else agents are at work. Another Space's chats are named only in
    /// that Space.
    @ViewBuilder
    private func elsewhere(_ threads: [BrowserAskThread]) -> some View {
        let counts = Dictionary(grouping: threads.filter { !model.offers($0) }, by: \.spaceID).mapValues(\.count)
        let spaces = model.browser.spaceModels.filter { counts[$0.id] != nil }
        if !spaces.isEmpty {
            Section("Other Spaces") {
                ForEach(spaces) { space in
                    Button {
                        model.send(.close)
                        model.selectSpace(space.id)
                        model.send(.present(.agents))
                    } label: {
                        LabeledContent {
                            Text(counts[space.id] ?? 0, format: .number)
                        } label: {
                            Label(
                                space.settings.name,
                                systemImage: OrbitSpacePicker.symbolName(for: space, isLocked: false))
                        }
                    }
                    .tint(.primary)
                }
            }
        }
    }
}
