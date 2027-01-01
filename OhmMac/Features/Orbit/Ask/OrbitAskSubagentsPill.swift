import SwiftUI

/// Only the open popover needs individual children. Streaming replies stay out of the composer's count.
struct OrbitAskSubagentsPill: View {
    // MARK: - Variables

    let threadID: UUID
    let actions: OrbitAskChatActions
    var compactSurface = false
    @State private var isPresented = false

    // MARK: - Body

    var body: some View {
        let summary = actions.ask.subagentSummary(for: threadID, visibleOnly: true)
        let active = summary.activeCount
        let total = summary.totalCount
        if total > 0 {
            Button {
                isPresented.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "person.2").foregroundStyle(.secondary)
                    Text(verbatim: active > 0 ? "\(active)/\(total)" : "\(total)").monospacedDigit()
                    if summary.hasChildPendingApproval {
                        Circle().fill(BrowserAskLifecycleState.needsInput.tone.color).frame(width: 7, height: 7)
                    } else if active > 0 {
                        OrbitQuietProgressRing(size: 12)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, compactSurface ? 8 : 10)
                .frame(height: compactSurface ? 26 : OrbitTokens.titlebarControlSize)
                .contentShape(.capsule)
            }
            .buttonStyle(
                OrbitPressButtonStyle(
                    cornerRadius: (compactSurface ? 26 : OrbitTokens.titlebarControlSize) / 2, showsHoverFill: true)
            )
            .background {
                if compactSurface {
                    Capsule().fill(.quaternary)
                }
            }
            .help(AgentTerminology.shared.subagents)
            .accessibilityLabel(AgentTerminology.shared.subagents)
            .accessibilityValue(
                summary.hasChildPendingApproval
                    ? String(localized: "\(active) of \(total) active, needs input")
                    : String(localized: "\(active) of \(total) active")
            )
            .ohmPopover(isPresented: $isPresented, arrowEdge: .bottom) {
                OrbitAskSubagentsPopover(ask: actions.ask, threadID: threadID) { childID in
                    isPresented = false
                    actions.open(childID)
                }
            }
        }
    }
}

private struct OrbitAskSubagentsPopover: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let threadID: UUID
    let open: (UUID) -> Void

    // MARK: - Body

    var body: some View {
        let items = ask.visibleSubagents(of: threadID)
        VStack(spacing: 0) {
            Text(AgentTerminology.shared.subagents).fontWeight(.semibold).frame(height: 36)
            Divider()
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(items) { item in
                        row(item)
                    }
                }
                .padding(OrbitFlyout.inset)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 384)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 360)
    }

    // MARK: - Actions - Rows

    private func row(_ item: AskSessionStore.AskSubagentItem) -> some View {
        HStack(spacing: 4) {
            Button {
                open(item.childThreadID)
            } label: {
                HStack(spacing: 10) {
                    OrbitProviderIcon(providerID: item.providerID, fallbackSymbol: "person.2", size: 16)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.displayTitle).fontWeight(.medium)
                        HStack(spacing: 6) {
                            Text(verbatim: item.state.title)
                                .foregroundStyle(item.state.tone.color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.fill.quaternary, in: .capsule)
                                .fixedSize()
                            if let mac = item.macName {
                                Label(mac, systemImage: "desktopcomputer").labelStyle(.titleAndIcon)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let start = item.startedAt {
                        if let end = item.finishedAt {
                            Text(verbatim: AskSessionStore.elapsedClock(since: start, relativeTo: end))
                                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        } else {
                            OrbitAgentTimer(since: start)
                        }
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(OrbitPressButtonStyle(cornerRadius: OrbitFlyout.rowRadius, showsHoverFill: true))
            .help(item.displayTitle)
            if item.isActive {
                OrbitButton(
                    systemImage: "stop.circle", accessibilityLabel: "Stop \(item.displayTitle)",
                    isEnabled: ask.canStopSubagent(item.childThreadID)
                ) {
                    guard ask.canStopSubagent(item.childThreadID) else { return }
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                }
            }
        }
    }
}
