import SwiftUI

/// Compact floating Liquid Glass pill above the composer showing live and completed subagents
/// for the current chat (`completed/total`), opening a native list sheet to inspect any subagent.
struct OrbitMobileSubagentsPill: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let chatID: UUID
    let onOpen: (UUID) -> Void

    @Environment(\.ohmAccent) private var ohmAccent
    @State private var isPresented = false

    // MARK: - Body

    var body: some View {
        let items = ask.visibleSubagents(of: chatID)
        if !items.isEmpty {
            let active = items.count(where: \.isActive)
            let completed = items.count - active
            let needsApproval = items.count(where: \.needsApproval)
            Button {
                UIApplication.shared.dismissKeyboard()
                isPresented = true
            } label: {
                HStack(spacing: 6) {
                    if needsApproval > 0 {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(BrowserAskLifecycleState.needsInput.tone.color)
                    } else if active > 0 {
                        OrbitQuietProgressRing(size: 13)
                            .foregroundStyle(ohmAccent)
                    }
                    Image(systemName: "person.2")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(verbatim: "\(completed)/\(items.count)")
                        .font(.footnote.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel(
                AgentTerminology.shared.clankerMode
                    ? (active > 0
                        ? Text("Mini-Clankers, \(completed) of \(items.count) complete, \(active) active")
                        : Text("Mini-Clankers, \(items.count) complete"))
                    : (active > 0
                        ? Text("Subagents, \(completed) of \(items.count) complete, \(active) active")
                        : Text("Subagents, \(items.count) complete"))
            )
            .sheet(isPresented: $isPresented) {
                OrbitMobileSubagentsSheet(ask: ask, chatID: chatID) { childID in
                    isPresented = false
                    onOpen(childID)
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }
}

private struct OrbitMobileSubagentsSheet: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let chatID: UUID
    let onOpen: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ohmAccent) private var ohmAccent

    // MARK: - Body

    var body: some View {
        let items = ask.visibleSubagents(of: chatID)
        let active = items.filter(\.isActive)
        let finished = items.filter { !$0.isActive }
        NavigationStack {
            List {
                if !active.isEmpty {
                    Section("Active") {
                        ForEach(active) { row($0) }
                    }
                }
                if !finished.isEmpty {
                    Section(active.isEmpty ? AgentTerminology.shared.subagents : String(localized: "Completed")) {
                        ForEach(finished) { row($0) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(AgentTerminology.shared.subagents)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Actions - Rows

    private func row(_ item: AskSessionStore.AskSubagentItem) -> some View {
        let canStop = item.isActive && ask.canStopSubagent(item.childThreadID)
        return HStack(spacing: 10) {
            Button {
                guard ask.visibleThread(item.childThreadID) != nil else { return }
                onOpen(item.childThreadID)
            } label: {
                HStack(spacing: 10) {
                    statusIcon(for: item)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.displayTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        subtitle(for: item)
                    }
                    Spacer(minLength: 8)
                    if let startedAt = item.startedAt, item.isActive {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(verbatim: AskSessionStore.elapsedClock(since: startedAt, relativeTo: context.date))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(verbatim: item.state.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if item.isActive {
                Button("Stop", systemImage: "stop.fill") {
                    guard ask.visibleThread(item.childThreadID) != nil else { return }
                    ask.cancelSubagent(childThreadID: item.childThreadID)
                }
                .labelStyle(.iconOnly)
                .font(.caption.weight(.semibold))
                .foregroundStyle(canStop ? .secondary : .quaternary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
                .padding(-7)
                .buttonStyle(.plain)
                .disabled(!canStop)
            }
        }
    }

    @ViewBuilder
    private func statusIcon(for item: AskSessionStore.AskSubagentItem) -> some View {
        if item.needsApproval {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(BrowserAskLifecycleState.needsInput.tone.color)
        } else if item.isActive {
            OrbitQuietProgressRing(size: 16).foregroundStyle(ohmAccent)
        } else if item.state == .failed {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(BrowserAskLifecycleState.failed.tone.color)
        } else if item.providerID != nil {
            OrbitProviderIcon(providerID: item.providerID, size: 16)
        } else {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func subtitle(for item: AskSessionStore.AskSubagentItem) -> some View {
        let detail = [item.macName, item.summary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        if !detail.isEmpty {
            Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}
