import SwiftUI

/// Borderless-safe mobile agent beads living inside iPad Topbar / Sidebar footer and iPhone bottom capsule.
/// Renders ZERO pixels when idle (`running + blocked == 0`).
struct OrbitMobileAgentBeadsPill: View {
    let ohm: OhmIntelligenceHost?
    var isBlocked: Bool = false
    let onOpenAsk: () -> Void

    @Environment(OhmKernel.self) private var core: OhmKernel?
    @Environment(\.colorScheme) private var colorScheme
    @State private var isSheetPresented = false

    private var ask: AskSessionStore? { ohm?.intelligence?.ask }

    private var lockedSpaceIDs: Set<UUID> {
        guard let core else { return [] }
        var locked = Set<UUID>()
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models where OrbitMobileTokens.isSpaceLocked(space, in: core) {
                locked.insert(space.id)
            }
        }
        return locked
    }

    private func spaceIDForTab(_ tabID: UUID) -> UUID? {
        guard let core else { return nil }
        for workspace in core.state.workspaces.values {
            for space in workspace.spaces.models where space.tabs.model(tabID) != nil {
                return space.id
            }
        }
        return nil
    }

    private var liveThreads: [BrowserAskThread] {
        guard !isBlocked, let ask else { return [] }
        let locked = lockedSpaceIDs
        return ask.visibleThreads(isSpaceLocked: { locked.contains($0) }, spaceIDForTab: spaceIDForTab)
            .filter { $0.pendingApproval != nil || $0.isRunning }
            .sorted { lhs, rhs in
                let lp = lhs.pendingApproval != nil ? 1 : 0
                let rp = rhs.pendingApproval != nil ? 1 : 0
                if lp != rp { return lp > rp }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    var body: some View {
        Group {
            if !isBlocked, !liveThreads.isEmpty {
                Button {
                    guard !isBlocked else { return }
                    isSheetPresented = true
                } label: {
                    HStack(spacing: 4) {
                        ForEach(Array(liveThreads.prefix(4))) { thread in
                            if thread.pendingApproval != nil {
                                ZStack {
                                    Circle()
                                        .fill(Color(red: 0.96, green: 0.39, blue: 0.28))
                                        .frame(width: 10, height: 10)
                                    Image(systemName: "exclamationmark")
                                        .font(.system(size: 6.5, weight: .heavy))
                                        .foregroundStyle(.white)
                                }
                            } else {
                                Circle()
                                    .fill(Color(red: 0.96, green: 0.72, blue: 0.18))
                                    .frame(width: 7, height: 7)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                    )
                    .contentShape(Capsule().inset(by: -9))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    liveThreads.count == 1
                        ? Text("1 active agent")
                        : Text("\(liveThreads.count) active agents")
                )
                .sheet(isPresented: $isSheetPresented) {
                    if !isBlocked {
                        NavigationStack {
                            List(liveThreads) { thread in
                                VStack(alignment: .leading, spacing: 8) {
                                    Button {
                                        guard !isBlocked else { return }
                                        let locked = lockedSpaceIDs
                                        ask?.selectThread(
                                            thread.id,
                                            isSpaceLocked: { locked.contains($0) },
                                            spaceIDForTab: spaceIDForTab
                                        )
                                        isSheetPresented = false
                                        onOpenAsk()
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
                                        OrbitMobileApprovalCard(
                                            approval: approval,
                                            isResolving: ask.resolvingApprovalIDs.contains(approval.id),
                                            errorMessage: ask.approvalErrorsByID[approval.id]
                                        ) { approvalID, allowed, chosenPath in
                                            guard !isBlocked else { return }
                                            ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: chosenPath)
                                        }
                                        .id(approval.id)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .navigationTitle("Agents")
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Open Ask") {
                                        guard !isBlocked else { return }
                                        isSheetPresented = false
                                        onOpenAsk()
                                    }
                                }
                            }
                        }
                        .presentationDetents([.medium])
                    }
                }
            }
        }
        .onChange(of: isBlocked) { _, blocked in
            if blocked { isSheetPresented = false }
        }
    }
}
