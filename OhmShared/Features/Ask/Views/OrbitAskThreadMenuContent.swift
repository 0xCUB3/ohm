import SwiftUI

/// Shared Ask thread switcher menu content grouped by triage bucket (Pinned, Active,
/// Working, Done) with SF Symbols on every row.
struct OrbitAskThreadMenuContent: View {
    // MARK: - Types

    private struct Buckets {
        var pinned: [BrowserAskThread] = []
        var active: [BrowserAskThread] = []
        var working: [BrowserAskThread] = []
        var done: [BrowserAskThread] = []
    }

    // MARK: - Variables

    let threads: [BrowserAskThread]
    let selectedThreadID: UUID?
    let onSelect: (UUID) -> Void
    var onNewThread: (() -> Void)? = nil
    var maxItemsPerSection: Int? = nil

    private var buckets: Buckets {
        var result = Buckets()
        for thread in threads where !thread.isArchived {
            if thread.isSettled {
                result.done.append(thread)
            } else if thread.isPinned {
                result.pinned.append(thread)
            } else if thread.isWorkingForShelf {
                result.working.append(thread)
            } else {
                result.active.append(thread)
            }
        }
        result.done.sort { ($0.settledAt ?? $0.updatedAt) > ($1.settledAt ?? $1.updatedAt) }
        return result
    }

    // MARK: - Body

    var body: some View {
        let grouped = buckets
        if let onNewThread {
            Button(action: onNewThread) {
                Label("New Thread", systemImage: "plus.bubble")
            }
            if !grouped.pinned.isEmpty || !grouped.active.isEmpty || !grouped.working.isEmpty
                || !grouped.done.isEmpty
            {
                Divider()
            }
        }

        if !grouped.pinned.isEmpty {
            Section("Pinned") {
                sectionRows(grouped.pinned, fallbackSymbol: "pin")
            }
        }
        if !grouped.active.isEmpty {
            Section("Active") {
                sectionRows(grouped.active, fallbackSymbol: "bubble.left")
            }
        }
        if !grouped.working.isEmpty {
            Section("Working") {
                sectionRows(grouped.working, fallbackSymbol: "bolt")
            }
        }
        if !grouped.done.isEmpty {
            Section("Done") {
                sectionRows(grouped.done, fallbackSymbol: "checkmark.circle")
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
