import AppKit
import SwiftUI

/// Searchable conversation history shared by Ask tabs and the inspector.
struct OrbitAskThreadSidebar: View {
    // MARK: - Static Variables

    /// The height of a list of one chat.
    private static let oneRow: CGFloat = 58

    // MARK: - Variables

    let ask: AskSessionStore
    let selectedThreadID: UUID?
    let isUndoOffered: Bool
    let onSelect: (UUID) -> Void
    let onUndoSettle: () -> Void
    let perform: (AskChatAction, BrowserAskThread) -> Void
    let browser: BrowserStore?
    /// Starts a chat, in a folder when given.
    let onNewThread: (AskFolder?) -> Void
    let onEditFolder: (AskFolder) -> Void
    /// Whether the list has its own button for a new chat.
    let showsNewThread: Bool
    let onExitSearch: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var renamingFieldFocused: Bool
    @State private var searchText = ""
    @State private var hoveredThreadID: UUID?
    /// Whether the rows are changing places, when the one that slides under the pointer isn't being pointed at yet.
    @State private var rowsAreMoving = false
    @State private var renamingThreadID: UUID?
    @State private var renameDraft = ""
    @AppStorage("ohm.ask.workingShelfEnabled") private var workingShelfEnabled = true
    @AppStorage("orbit.ask.pinnedShelfExpanded") private var pinnedExpanded = true
    @AppStorage("orbit.ask.activeShelfExpanded") private var activeExpanded = true
    @AppStorage("orbit.ask.workingShelfExpanded") private var workingExpanded = true
    @AppStorage("orbit.ask.otherSpacesExpanded") private var elsewhereExpanded = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var settledExpanded = false

    @AppStorage(OrbitAskFolderFilter.groupsKey) private var groupsByFolder = false
    private let closedFolders = OrbitAskClosedFolders()

    private var showHost: Bool { ask.hosts.count > 1 }

    // MARK: - Body

    var body: some View {
        let currentBuckets = ask.triageBuckets(
            in: browser?.shownSpace?.id, workingShelfEnabled: workingShelfEnabled, query: searchText)
        let folders = ask.folderChoices(in: browser?.shownSpace?.id)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                OrbitSettingsSearchField(
                    text: $searchText, accessibilityLabel: String(localized: "Search Chats"), onExit: onExitSearch)
                if !folders.isEmpty {
                    OrbitAskFolderFilter(ask: ask, choices: folders).menuStyle(.button).buttonStyle(.borderless)
                        .fixedSize()
                }
                if showsNewThread {
                    Button("New Chat", systemImage: "square.and.pencil") { onNewThread(nil) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("New Chat")
                        .accessibilityIdentifier("orbit-ask-new-thread")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if currentBuckets.isEmpty {
                Text(searchText.isEmpty ? "No Chats" : "No Results")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !searchText.isEmpty {
                threadList {
                    threadSection("Pinned", isExpanded: .constant(true), items: currentBuckets.pinned)
                    threadSection("Active", isExpanded: .constant(true), items: currentBuckets.active)
                    threadSection("Working", isExpanded: .constant(true), items: currentBuckets.working)
                    threadSection("Settled", isExpanded: .constant(true), items: currentBuckets.settled)
                }
            } else {
                threadList {
                    threadSection("Pinned", isExpanded: $pinnedExpanded, items: currentBuckets.pinned)
                    if groupsByFolder, !folders.isEmpty {
                        ForEach(ask.folderGroups(of: currentBuckets.active + currentBuckets.working)) {
                            folderSection($0)
                        }
                    } else {
                        threadSection("Active", isExpanded: $activeExpanded, items: currentBuckets.active)
                        threadSection("Working", isExpanded: $workingExpanded, items: currentBuckets.working)
                    }
                    threadSection("Other Spaces", isExpanded: $elsewhereExpanded, items: currentBuckets.elsewhere)
                }
            }
            if isUndoOffered || searchText.isEmpty { settledShelf(currentBuckets.settled) }
        }
        // What the person types filters at once. A chat that leaves a shelf goes as the others close the gap.
        .transaction(value: searchText) { $0.animation = nil }
        .animation(reduceMotion ? nil : .default, value: currentBuckets.ids)
        .animation(reduceMotion ? nil : .default, value: settledExpanded)
        .animation(reduceMotion ? nil : .default, value: currentBuckets.settled.contains { $0.id == selectedThreadID })
        .animation(reduceMotion ? nil : .default, value: isUndoOffered)
        .onChange(of: currentBuckets.ids) { rowsAreMoving = true }
        .task { await ask.readFolders() }
        .task(id: currentBuckets.ids) {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { rowsAreMoving = false }
        }
    }

    // MARK: - Actions - Lists

    private func threadList(@ViewBuilder content: () -> some View) -> some View {
        List(selection: Binding(get: { selectedThreadID }, set: { if let id = $0 { onSelect(id) } }), content: content)
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
    }

    /// The settled chats, behind a bar that rests at the bottom, says how many there are and opens upward.
    @ViewBuilder
    private func settledShelf(_ items: [BrowserAskThread]) -> some View {
        if !items.isEmpty {
            Divider()
            Button {
                settledExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text("Settled")
                    Text(items.count, format: .number).monospacedDigit().foregroundStyle(.tertiary)
                        .contentTransition(.numericText(value: Double(items.count)))
                    Spacer()
                    Image(systemName: "chevron.up")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(settledExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(settledExpanded ? Text("Expanded") : Text("Collapsed"))
            .overlay(alignment: .trailing) {
                if isUndoOffered {
                    Button("Undo", action: onUndoSettle).controlSize(.small).padding(.trailing, 36)
                }
            }
            // Closed, it still shows the chat that is open, and rises by that one row.
            let shown = settledExpanded ? items : items.filter { $0.id == selectedThreadID }
            if !shown.isEmpty, searchText.isEmpty {
                threadList { ForEach(shown) { threadRow($0).tag($0.id) } }
                    .scrollDisabled(!settledExpanded)
                    .frame(height: settledExpanded ? nil : Self.oneRow)
            }
        }
    }

    // MARK: - Actions - Rows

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

    private func folderSection(_ group: AskFolderGroup) -> some View {
        let isExpanded = closedFolders.isExpanded(group.id)
        return Section(isExpanded: isExpanded) {
            ForEach(group.chats) { threadRow($0, group: group).tag($0.id) }
        } header: {
            OrbitAskFolderHeader(
                ask: ask, group: group, isExpanded: isExpanded.wrappedValue, onNewChat: { onNewThread($0) },
                onEdit: onEditFolder)
        }
    }

    @ViewBuilder
    private func threadRow(_ item: BrowserAskThread, group: AskFolderGroup? = nil) -> some View {
        if renamingThreadID == item.id {
            TextField("Chat title", text: $renameDraft)
                .focused($renamingFieldFocused)
                .onAppear { renamingFieldFocused = true }
                .onSubmit { commitRename(for: item) }
                .onExitCommand { cancelRename() }
                .onChange(of: renamingFieldFocused) { was, focused in
                    if was, !focused, renamingThreadID == item.id { commitRename(for: item) }
                }
        } else {
            let isHovered = item.id == hoveredThreadID && !rowsAreMoving
            OrbitAskSidebarRowContent(
                snapshot: OrbitAskSidebarRowSnapshot.from(
                    thread: item, ask: ask, space: browser?.otherSpace(of: item, in: ask), group: group),
                showHost: showHost,
                isSelected: item.id == selectedThreadID,
                hidesRelativeTime: isHovered
            )
            // Over the time, which keeps its place, so nothing in the row moves under the pointer.
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    AskChatActionButton(action: .settle, chat: item, perform: perform)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(item.lifecycleState.settleBlocker == nil ? .primary : .tertiary)
                }
            }
            .animation(.easeOut(duration: 0.15), value: isHovered)
            .frame(minHeight: 38)
            .onHover { hovering in
                if hovering {
                    hoveredThreadID = item.id
                } else if hoveredThreadID == item.id {
                    hoveredThreadID = nil
                }
            }
            .askChatSwipes(for: item, perform: perform)
            .contextMenu {
                Group {
                    ForEach(AskChatAction.allCases.filter { $0 != .delete }) { action in
                        AskChatActionButton(action: action, chat: item, perform: perform)
                    }
                    Divider()
                    Button("Rename", systemImage: "pencil") {
                        renameDraft = item.title
                        renamingThreadID = item.id
                    }
                    if let browser { AskChatSpaceMenu(chat: item, ask: ask, browser: browser) }
                    AskChatMacMenu(chat: item, ask: ask)
                    AskChatActionButton(action: .delete, chat: item, perform: perform)
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }

    private func commitRename(for item: BrowserAskThread) {
        if ask.isVisible(item) {
            ask.renameThread(item.id, to: renameDraft)
        }
        cancelRename()
    }

    private func cancelRename() {
        renamingThreadID = nil
        renamingFieldFocused = false
    }
}
