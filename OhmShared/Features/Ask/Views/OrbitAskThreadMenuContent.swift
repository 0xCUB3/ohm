import SwiftUI

/// Shared Ask thread switcher menu content grouped by triage bucket (Pinned, Active,
/// Working, Done) with SF Symbols on every row.
struct OrbitAskThreadMenuContent: View {
    // MARK: - Variables

    let buckets: AskSessionStore.TriageBuckets
    let selectedThreadID: UUID?
    let onSelect: (UUID) -> Void
    var onNewThread: (() -> Void)? = nil
    var maxItemsPerSection: Int? = nil

    // MARK: - Body

    var body: some View {
        if let onNewThread {
            Button(action: onNewThread) {
                Label("New Thread", systemImage: "plus.bubble")
            }
            if !buckets.isEmpty {
                Divider()
            }
        }

        if !buckets.pinned.isEmpty {
            Section("Pinned") {
                sectionRows(buckets.pinned, fallbackSymbol: "pin")
            }
        }
        if !buckets.active.isEmpty {
            Section("Active") {
                sectionRows(buckets.active, fallbackSymbol: "bubble.left")
            }
        }
        if !buckets.working.isEmpty {
            Section("Working") {
                sectionRows(buckets.working, fallbackSymbol: "bolt")
            }
        }
        if !buckets.settled.isEmpty {
            Section("Done") {
                sectionRows(buckets.settled, fallbackSymbol: "checkmark.circle")
            }
        }
    }

    // MARK: - Subviews

    @ViewBuilder
    private func sectionRows(_ items: [BrowserAskThread], fallbackSymbol: String) -> some View {
        let visible = maxItemsPerSection.map { Array(items.prefix($0)) } ?? items
        ForEach(visible) { thread in
            Button {
                onSelect(thread.id)
            } label: {
                Label(
                    threadLabel(for: thread),
                    systemImage: rowSymbol(for: thread, fallback: fallbackSymbol)
                )
            }
        }
    }

    private func threadLabel(for thread: BrowserAskThread) -> String {
        let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = title.isEmpty ? String(localized: "New Thread") : title
        if let workspace = thread.workspaceName, !workspace.isEmpty {
            return "\(displayTitle) [\(workspace)]"
        }
        return displayTitle
    }

    private func rowSymbol(for thread: BrowserAskThread, fallback: String) -> String {
        if thread.id == selectedThreadID { return "checkmark" }
        if thread.pendingApproval != nil { return "exclamationmark.circle" }
        if thread.isRunning { return "bolt" }
        return fallback
    }
}
