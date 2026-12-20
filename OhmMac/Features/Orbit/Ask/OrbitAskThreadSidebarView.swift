import SwiftUI

/// Thread triage sidebar with Pinned, Active, collapsible Working and Settled shelves,
/// customizable thread row cards, hover quick-settle, and subtle undo toast.
struct OrbitAskThreadSidebar: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedThreadID: UUID?
    let recentlySettledID: UUID?
    let onSelect: (UUID) -> Void
    let onSettle: (UUID) -> Void
    let onUndoSettle: () -> Void
    let onNewThread: (_ hostDeviceID: UUID?, _ workspacePath: String?) -> Void
    let isSpaceLocked: (UUID) -> Bool
    var spaceIDForTab: (UUID) -> UUID? = { _ in nil }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFieldFocused: Bool
    @FocusState private var renamingFieldFocused: Bool
    @State private var layoutStore = AskSidebarRowLayoutStore.shared
    @State private var searchText = ""
    @State private var showsSearch = false
    @State private var showsLayoutSheet = false
    @State private var renamingThreadID: UUID?
    @State private var renameDraft = ""
    @State private var threadPendingDeletion: BrowserAskThread?
    @AppStorage("orbit.ask.workingShelfExpanded") private var workingExpanded = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var settledExpanded = false

    private var layout: AskSidebarRowLayout { layoutStore.layout }
    private var showHost: Bool { ask.hosts.count > 1 }
    private var buckets: AskSessionStore.TriageBuckets {
        ask.triageBuckets(
            workingShelfEnabled: layout.workingShelfEnabled,
            query: searchText,
            isSpaceLocked: isSpaceLocked,
            spaceIDForTab: spaceIDForTab
        )
    }
    private var showsWorkingShelf: Bool { layout.workingShelfEnabled && !buckets.working.isEmpty }
    private var showsBottomShelves: Bool { showsWorkingShelf || !buckets.settled.isEmpty }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            sidebarHeader
            Rectangle().fill(OrbitTokens.hairlineDivider(for: colorScheme)).frame(height: 0.5)
            if showsSearch { searchBar }

            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) { topSections }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: .infinity)

                    if showsBottomShelves {
                        Rectangle().fill(OrbitTokens.hairlineDivider(for: colorScheme)).frame(height: 0.5)
                        bottomShelves.padding(.horizontal, 6).padding(.vertical, 6)
                    }
                }

                if recentlySettledID != nil {
                    undoPill
                        .padding(.horizontal, 8)
                        .padding(.bottom, showsBottomShelves ? 44 : 8)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .background { Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.022) }
        .sheet(isPresented: $showsLayoutSheet) { OrbitSidebarRowLayoutSheet(store: layoutStore) }
        .confirmationDialog(
            "Delete Thread?",
            isPresented: Binding(
                get: { threadPendingDeletion != nil },
                set: { if !$0 { threadPendingDeletion = nil } }
            ),
            titleVisibility: .visible,
            presenting: threadPendingDeletion
        ) { thread in
            Button("Delete", role: .destructive) {
                if ask.isThreadVisible(thread, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) {
                    ask.deleteThread(thread.id)
                }
                threadPendingDeletion = nil
            }
            Button("Cancel", role: .cancel) {
                threadPendingDeletion = nil
            }
        } message: { thread in
            Text("“\(thread.title)” will be permanently deleted.")
        }
    }

    // MARK: - Actions - Header & Search

    private var newThreadIcon: some View {
        Image(systemName: "square.and.pencil")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
    }

    private var sidebarHeader: some View {
        HStack(spacing: 6) {
            Text("Threads").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 0)

            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    showsSearch.toggle()
                    if !showsSearch {
                        searchText = ""
                        searchFieldFocused = false
                    }
                }
                if showsSearch {
                    DispatchQueue.main.async { searchFieldFocused = true }
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(showsSearch ? .primary : .secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94, showsHoverFill: true))
            .accessibilityLabel("Filter threads")
            .help("Filter threads")

            Button {
                showsLayoutSheet = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94, showsHoverFill: true))
            .accessibilityLabel("Customize sidebar rows")
            .help("Customize sidebar rows")

            if showHost {
                Menu {
                    ForEach(ask.hosts, id: \.id) { host in
                        Button {
                            onNewThread(host.id, nil)
                        } label: {
                            Label(
                                host.isReachable ? host.name : "\(host.name) (Offline)",
                                systemImage: host.symbol
                            )
                        }
                        .disabled(!host.isReachable && !host.isLocal)
                    }
                    .labelStyle(.titleAndIcon)
                } label: {
                    newThreadIcon
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("New Thread")
                .help("New Thread")
            } else {
                Button {
                    onNewThread(nil, nil)
                } label: {
                    newThreadIcon
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94, showsHoverFill: true))
                .accessibilityLabel("New Thread")
                .help("New Thread")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: OrbitTokens.topbarHeight)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            TextField("Filter threads…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($searchFieldFocused)
                .onAppear {
                    DispatchQueue.main.async {
                        if showsSearch { searchFieldFocused = true }
                    }
                }
                .onExitCommand {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                        searchText = ""
                        showsSearch = false
                        searchFieldFocused = false
                    }
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94))
                .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)) }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    // MARK: - Actions - Sections

    @ViewBuilder
    private var topSections: some View {
        if !buckets.pinned.isEmpty {
            Text("Pinned")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 9)
                .padding(.vertical, 2)
            ForEach(buckets.pinned) { threadRow($0) }
            if !buckets.active.isEmpty {
                Rectangle()
                    .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                    .frame(height: 0.5)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
        }

        if !buckets.active.isEmpty {
            ForEach(buckets.active) { threadRow($0) }
        } else if buckets.pinned.isEmpty && buckets.working.isEmpty {
            Text(
                !searchText.isEmpty
                    ? "No matching threads"
                    : (buckets.settled.isEmpty ? "No threads yet" : "All settled")
            )
            .font(.system(size: 12))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .padding(.top, 28)
        }
    }

    private var bottomShelves: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsWorkingShelf {
                shelfSection(
                    title: String(localized: "Working"),
                    items: buckets.working,
                    isExpanded: workingExpanded,
                    showsLiveSpinner: true,
                    maxHeight: 168
                ) { workingExpanded.toggle() }
            }
            if !buckets.settled.isEmpty {
                shelfSection(
                    title: String(localized: "Settled"),
                    items: buckets.settled,
                    isExpanded: settledExpanded || !searchText.isEmpty,
                    showsLiveSpinner: false,
                    maxHeight: 224
                ) { settledExpanded.toggle() }
            }
        }
    }

    @ViewBuilder
    private func shelfSection(
        title: String,
        items: [BrowserAskThread],
        isExpanded: Bool,
        showsLiveSpinner: Bool,
        maxHeight: CGFloat,
        onToggle: @escaping () -> Void
    ) -> some View {
        OrbitAskShelfRowButton(
            title: title,
            count: items.count,
            isExpanded: isExpanded,
            showsLiveSpinner: showsLiveSpinner
        ) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { onToggle() }
        }
        if isExpanded {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { threadRow($0) }
                }
            }
            .frame(maxHeight: maxHeight)
        }
    }

    // MARK: - Actions - Rows

    private func toggleSettle(for item: BrowserAskThread) {
        if item.isSettled {
            ask.unsettleThread(item.id)
        } else {
            onSettle(item.id)
        }
    }

    @ViewBuilder
    private func threadRow(_ item: BrowserAskThread) -> some View {
        if renamingThreadID == item.id {
            HStack(spacing: 6) {
                TextField("Thread title", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($renamingFieldFocused)
                    .onAppear {
                        DispatchQueue.main.async {
                            if renamingThreadID == item.id { renamingFieldFocused = true }
                        }
                    }
                    .onSubmit {
                        if ask.isThreadVisible(item, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) {
                            ask.renameThread(item.id, to: renameDraft)
                        }
                        renamingThreadID = nil
                        renamingFieldFocused = false
                    }
                    .onExitCommand {
                        renamingThreadID = nil
                        renamingFieldFocused = false
                    }
                Button("Save") {
                    if ask.isThreadVisible(item, isSpaceLocked: isSpaceLocked, spaceIDForTab: spaceIDForTab) {
                        ask.renameThread(item.id, to: renameDraft)
                    }
                    renamingThreadID = nil
                    renamingFieldFocused = false
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.96))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.08)) }
        } else {
            OrbitAskSidebarThreadCard(
                snapshot: OrbitAskSidebarRowSnapshot.from(thread: item, ask: ask),
                layout: layout,
                showHost: showHost,
                isSelected: item.id == selectedThreadID,
                canQuickSettle: item.canSettle || item.isSettled,
                onSelect: { onSelect(item.id) },
                onQuickToggleSettle: { toggleSettle(for: item) }
            )
            .contextMenu {
                if item.canSettle || item.isSettled {
                    Button {
                        toggleSettle(for: item)
                    } label: {
                        Label(
                            item.isSettled ? "Unsettle" : "Settle",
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
                    DispatchQueue.main.async { renamingFieldFocused = true }
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    threadPendingDeletion = item
                } label: {
                    Label("Delete Thread", systemImage: "trash")
                }
            }
        }
    }

    private var undoPill: some View {
        HStack(spacing: 8) {
            Text("Settled thread").font(.system(size: 11.5)).foregroundStyle(.primary)
            Spacer(minLength: 4)
            Button("Undo", action: onUndoSettle)
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.96))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .orbitFloatCard(cornerRadius: 9, colorScheme: colorScheme)
    }
}

/// Collapsible shelf row (`Settled        144 >` / `Working   ◌ 2 >`) anchored at the bottom of the sidebar.
private struct OrbitAskShelfRowButton: View {
    // MARK: - Variables

    let title: String
    let count: Int
    let isExpanded: Bool
    let showsLiveSpinner: Bool
    let action: () -> Void

    // MARK: - Body

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if showsLiveSpinner {
                    ProgressView().controlSize(.mini).scaleEffect(0.52).frame(width: 10, height: 10)
                }
                Text(verbatim: title).font(.system(size: 12.5, weight: .regular)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text("\(count)").font(.system(size: 12)).monospacedDigit().foregroundStyle(.tertiary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.985, cornerRadius: 7, showsHoverFill: true))
    }
}

/// Interactive thread card with quiet hover background and 1-click hover Settle / Unsettle button.
private struct OrbitAskSidebarThreadCard: View {
    // MARK: - Variables

    let snapshot: OrbitAskSidebarRowSnapshot
    let layout: AskSidebarRowLayout
    let showHost: Bool
    let isSelected: Bool
    let canQuickSettle: Bool
    let onSelect: () -> Void
    let onQuickToggleSettle: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var cardFill: Color {
        if isSelected { return OrbitTokens.activeTabFill(for: colorScheme) }
        return isHovered ? OrbitTokens.hoverFill(for: colorScheme) : Color.clear
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: onSelect) {
                OrbitAskSidebarRowContent(
                    snapshot: snapshot,
                    layout: layout,
                    showHost: showHost,
                    isSelected: isSelected,
                    isHovered: isHovered
                )
                .padding(.leading, 9)
                .padding(.trailing, isHovered && canQuickSettle ? 28 : 9)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(cardFill) }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.985))

            if isHovered && canQuickSettle {
                Button(action: onQuickToggleSettle) {
                    Image(systemName: snapshot.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.06))
                        }
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.94, cornerRadius: 5, showsHoverFill: true))
                .padding(.trailing, 5)
                .accessibilityLabel(snapshot.isSettled ? "Reopen thread" : "Settle thread")
                .help(snapshot.isSettled ? "Reopen thread" : "Settle thread")
                .transition(.opacity)
            }
        }
        .onHover { hovering in withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { isHovered = hovering } }
    }
}
