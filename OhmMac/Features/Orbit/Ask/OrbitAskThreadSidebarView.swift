import AppKit
import SwiftUI

/// Searchable conversation history shared by Ask tabs and the inspector.
struct OrbitAskThreadSidebar: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedThreadID: UUID?
    let recentlySettledID: UUID?
    let onSelect: (UUID) -> Void
    let onSettle: (UUID) -> Void
    let onUndoSettle: () -> Void
    let onRequestDelete: (BrowserAskThread) -> Void
    let isSpaceLocked: (UUID) -> Bool
    var spaceIDForTab: (UUID) -> UUID? = { _ in nil }

    let onNewThread: (() -> Void)?
    let onExitSearch: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var renamingFieldFocused: Bool
    @State private var searchText = ""
    @State private var hoveredThreadID: UUID?
    @State private var renamingThreadID: UUID?
    @State private var renameDraft = ""
    @AppStorage("ohm.ask.workingShelfEnabled") private var workingShelfEnabled = true
    @AppStorage("orbit.ask.pinnedShelfExpanded") private var pinnedExpanded = true
    @AppStorage("orbit.ask.activeShelfExpanded") private var activeExpanded = true
    @AppStorage("orbit.ask.workingShelfExpanded") private var workingExpanded = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var settledExpanded = false

    private var showHost: Bool { ask.hosts.count > 1 }

    // MARK: - Body

    var body: some View {
        let currentBuckets = ask.triageBuckets(
            workingShelfEnabled: workingShelfEnabled,
            query: searchText,
            isSpaceLocked: isSpaceLocked,
            spaceIDForTab: spaceIDForTab
        )
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                OrbitAskSearchField(text: $searchText, onExit: onExitSearch)
                if let onNewThread {
                    Button("New Thread", systemImage: "square.and.pencil", action: onNewThread)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("New Thread")
                        .accessibilityIdentifier("orbit-ask-new-thread")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if currentBuckets.isEmpty {
                Text(searchText.isEmpty ? "No Threads" : "No Results")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: Binding(get: { selectedThreadID }, set: { if let id = $0 { onSelect(id) } })) {
                    threadSection("Pinned", isExpanded: $pinnedExpanded, items: currentBuckets.pinned)
                    threadSection("Active", isExpanded: $activeExpanded, items: currentBuckets.active)
                    threadSection("Working", isExpanded: $workingExpanded, items: currentBuckets.working)
                    threadSection(
                        "Settled", isExpanded: searchText.isEmpty ? $settledExpanded : .constant(true),
                        items: currentBuckets.settled)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }

            if recentlySettledID != nil {
                Divider()
                HStack {
                    Text("Settled").foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo", action: onUndoSettle)
                }
                .controlSize(.small)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .animation(reduceMotion ? nil : .default, value: recentlySettledID)
    }

    // MARK: - Actions - Rows

    private func toggleSettle(for item: BrowserAskThread) {
        guard ask.isThreadVisible(item, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) else { return }
        if item.isSettled {
            ask.unsettleThread(item.id)
        } else {
            onSettle(item.id)
        }
    }

    @ViewBuilder
    private func threadSection(
        _ title: LocalizedStringKey, isExpanded: Binding<Bool>, items: [BrowserAskThread]
    ) -> some View {
        if !items.isEmpty {
            Section(title, isExpanded: isExpanded) {
                ForEach(items) { threadRow($0).tag($0.id) }
            }
        }
    }

    @ViewBuilder
    private func threadRow(_ item: BrowserAskThread) -> some View {
        if renamingThreadID == item.id {
            TextField("Thread title", text: $renameDraft)
                .focused($renamingFieldFocused)
                .onAppear { renamingFieldFocused = true }
                .onSubmit { commitRename(for: item) }
                .onExitCommand { cancelRename() }
                .onChange(of: renamingFieldFocused) { was, focused in
                    if was, !focused, renamingThreadID == item.id { commitRename(for: item) }
                }
        } else {
            let showsSettle = item.id == hoveredThreadID && (item.canSettle || item.isSettled)
            HStack(spacing: 6) {
                OrbitAskSidebarRowContent(
                    snapshot: OrbitAskSidebarRowSnapshot.from(thread: item, ask: ask),
                    showHost: showHost,
                    isSelected: item.id == selectedThreadID,
                    hidesRelativeTime: showsSettle
                )
                if showsSettle {
                    Button(item.isSettled ? "Reopen" : "Settle", systemImage: settleSymbol(for: item)) {
                        toggleSettle(for: item)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(item.isSettled ? "Reopen" : "Settle")
                }
            }
            .frame(minHeight: 32)
            .onHover { hovering in
                if hovering {
                    hoveredThreadID = item.id
                } else if hoveredThreadID == item.id {
                    hoveredThreadID = nil
                }
            }
            .contextMenu {
                Group {
                    if item.canSettle || item.isSettled {
                        Button(item.isSettled ? "Reopen" : "Settle", systemImage: settleSymbol(for: item)) {
                            toggleSettle(for: item)
                        }
                    }
                    Button(item.isPinned ? "Unpin" : "Pin", systemImage: item.isPinned ? "pin.slash" : "pin") {
                        ask.togglePin(item.id)
                    }
                    if item.hasCompletedRun {
                        Button("Mark Unread", systemImage: "circle.badge") { ask.markUnread(item.id) }
                    }
                    Divider()
                    Button("Rename", systemImage: "pencil") {
                        renameDraft = item.title
                        renamingThreadID = item.id
                    }
                    Button("Delete…", systemImage: "trash", role: .destructive) { onRequestDelete(item) }
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }

    private func settleSymbol(for item: BrowserAskThread) -> String {
        item.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
    }

    private func commitRename(for item: BrowserAskThread) {
        if ask.isThreadVisible(item, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) {
            ask.renameThread(item.id, to: renameDraft)
        }
        cancelRename()
    }

    private func cancelRename() {
        renamingThreadID = nil
        renamingFieldFocused = false
    }
}

/// The system search field, whose Escape first clears the text and then leaves.
private struct OrbitAskSearchField: NSViewRepresentable {
    // MARK: - Types

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: OrbitAskSearchField

        init(parent: OrbitAskSearchField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)), parent.text.isEmpty else { return false }
            parent.onExit()
            return true
        }
    }

    // MARK: - Variables

    @Binding var text: String
    let onExit: () -> Void

    // MARK: - Actions

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = String(localized: "Search")
        field.setAccessibilityLabel(String(localized: "Search Threads"))
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }
}
