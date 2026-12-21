import SwiftUI

/// Native macOS sidebar listing Ask threads with collapsible Pinned, Active, Working, and Done sections.
struct OrbitAskThreadSidebar: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedThreadID: UUID?
    let recentlySettledID: UUID?
    let onSelect: (UUID) -> Void
    let onSettle: (UUID) -> Void
    let onUndoSettle: () -> Void
    let onNewThread: (_ hostDeviceID: UUID?, _ workspacePath: String?) -> Void
    let onRequestDelete: (BrowserAskThread) -> Void
    let isSpaceLocked: (UUID) -> Bool
    var spaceIDForTab: (UUID) -> UUID? = { _ in nil }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFieldFocused: Bool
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
            sidebarHeader
            Rectangle().fill(OrbitTokens.hairlineDivider(for: colorScheme)).frame(height: 0.5)
            searchField

            ZStack(alignment: .bottom) {
                if currentBuckets.isEmpty {
                    Text(searchText.isEmpty ? "No threads yet" : "No matching threads")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if !currentBuckets.pinned.isEmpty {
                                threadSection("Pinned", isExpanded: $pinnedExpanded, items: currentBuckets.pinned)
                            }
                            if !currentBuckets.active.isEmpty {
                                threadSection("Active", isExpanded: $activeExpanded, items: currentBuckets.active)
                            }
                            if !currentBuckets.working.isEmpty {
                                threadSection(
                                    "Working (\(currentBuckets.working.count))",
                                    isExpanded: $workingExpanded,
                                    items: currentBuckets.working
                                )
                            }
                            if !currentBuckets.settled.isEmpty {
                                threadSection(
                                    "Done (\(currentBuckets.settled.count))",
                                    isExpanded: searchText.isEmpty ? $settledExpanded : .constant(true),
                                    items: currentBuckets.settled
                                )
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                }

                if recentlySettledID != nil {
                    undoPill
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .background(.clear)
    }

    // MARK: - Actions - Header & Search

    private var sidebarHeader: some View {
        HStack(spacing: 6) {
            Text("Threads").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 0)

            Button {
                onNewThread(nil, nil)
            } label: {
                newThreadIcon
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94, showsHoverFill: true))
            .accessibilityLabel("New Thread")
            .help("New Thread")
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: OrbitTokens.topbarHeight)
    }

    private var newThreadIcon: some View {
        Image(systemName: "square.and.pencil")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
    }

    private var searchField: some View {
        HStack(spacing: 4) {
            TextField("Filter threads…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .focused($searchFieldFocused)
                .onExitCommand {
                    searchText = ""
                    searchFieldFocused = false
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: - Actions - Rows

    private func toggleDone(for item: BrowserAskThread) {
        if item.isSettled {
            ask.unsettleThread(item.id)
        } else {
            onSettle(item.id)
        }
    }

    @ViewBuilder
    private func threadSection(_ title: String, isExpanded: Binding<Bool>, items: [BrowserAskThread]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    isExpanded.wrappedValue.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded.wrappedValue {
                ForEach(items) { threadRow($0) }
            }
        }
    }

    @ViewBuilder
    private func threadRow(_ item: BrowserAskThread) -> some View {
        if renamingThreadID == item.id {
            HStack(spacing: 6) {
                TextField("Thread title", text: $renameDraft)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .focused($renamingFieldFocused)
                    .onAppear { renamingFieldFocused = true }
                    .onSubmit { commitRename(for: item) }
                    .onExitCommand { cancelRename() }
                Button("Save") { commitRename(for: item) }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        } else {
            let isSelected = item.id == selectedThreadID
            let isHovered = item.id == hoveredThreadID
            Button {
                onSelect(item.id)
            } label: {
                OrbitAskSidebarRowContent(
                    snapshot: OrbitAskSidebarRowSnapshot.from(thread: item, ask: ask),
                    showHost: showHost,
                    isSelected: isSelected,
                    isHovered: isHovered
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isSelected
                        ? Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.085)
                        : isHovered
                            ? Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
                            : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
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
                        Button {
                            toggleDone(for: item)
                        } label: {
                            Label(
                                item.isSettled ? "Reopen" : "Mark as Done",
                                systemImage: item.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                            )
                        }
                    }
                    Button {
                        ask.togglePin(item.id)
                    } label: {
                        Label(item.isPinned ? "Unpin" : "Pin", systemImage: item.isPinned ? "pin.slash" : "pin")
                    }
                    if item.hasCompletedRun {
                        Button {
                            ask.markUnread(item.id)
                        } label: {
                            Label("Mark Unread", systemImage: "circle.badge")
                        }
                    }
                    Divider()
                    Button {
                        renameDraft = item.title
                        renamingThreadID = item.id
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        onRequestDelete(item)
                    } label: {
                        Label("Delete…", systemImage: "trash")
                    }
                }
                .labelStyle(.titleAndIcon)
            }
        }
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

    private var undoPill: some View {
        HStack(spacing: 8) {
            Text("Marked as Done").font(.system(size: 11.5)).foregroundStyle(.primary)
            Spacer(minLength: 4)
            Button("Undo", action: onUndoSettle)
                .buttonStyle(.borderless)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .orbitFloatCard(cornerRadius: 9, colorScheme: colorScheme)
    }
}
