import AppKit
import OhmAgentRuntime
import OhmMemory
import SwiftUI
import UniformTypeIdentifiers

private typealias AskSource = BrowserAskPageContext.Source

extension BrowserRootModel {
    func askPage(_ id: UUID) -> BrowserPage? {
        guard !browser.isPrivateBrowsing, !selectedSpaceIsLocked, let space = browser.shownSpace,
            space.tabs.models.contains(where: { $0.id == id && !$0.isStartPage })
        else { return nil }
        return pages.residentPage(matching: .init(tabID: id, spaceID: space.id, profileID: space.profileID))
    }

    func askSource(_ id: UUID) -> BrowserAskPageContext.Source? {
        guard let page = askPage(id), let url = page.linkToCopy?.url,
            url.user == nil, url.password == nil, ["http", "https"].contains(url.scheme?.lowercased())
        else { return nil }
        let title = page.live.title.isEmpty ? url.host() ?? url.absoluteString : String(page.live.title.prefix(160))
        return .init(id: id, address: url.absoluteString, title: title)
    }

    /// Only resident pages in this window's unlocked Space, never a fallback tab.
    func readSources(_ picks: [BrowserAskPageContext.Source]) async -> [BrowserAskPageContext.Source]? {
        guard (1...6).contains(picks.count), let space = browser.shownSpace?.id else { return nil }
        var result: [BrowserAskPageContext.Source] = []
        for var source in picks {
            guard !Task.isCancelled, space == browser.shownSpace?.id,
                askSource(source.id)?.address == source.address, let page = askPage(source.id),
                let raw = await page.enginePage.evaluate(
                    """
                    const root = document.querySelector('main,article') || document.body;
                    const nodes = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
                    let text = '', node;
                    while (text.length < 4500 && (node = nodes.nextNode())) {
                      const el = node.parentElement, value = node.data.trim();
                      if (value && el && !el.isContentEditable && !el.closest('textarea,select,script,style,[hidden],[aria-hidden=true]') &&
                          el.checkVisibility({visibilityProperty:true, opacityProperty:true})) text += value + '\\n';
                    }
                    return text.trim().slice(0,4500);
                    """,
                    in: .agent, timeout: .milliseconds(900))?.json,
                let text = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)), !text.isEmpty,
                page === askPage(source.id)
            else { return nil }
            source.excerpt = text
            result.append(source)
        }
        guard !Task.isCancelled, space == browser.shownSpace?.id,
            picks.allSatisfy({ askSource($0.id)?.address == $0.address })
        else { return nil }
        return result
    }
}

extension BrowserAskPageContext {
    @MainActor
    init?(page: BrowserPage?) {
        guard let page, let link = page.linkToCopy, link.url != nil else {
            return nil
        }
        self.init(link: link, title: page.live.title)
    }
}

/// Ultra-minimal Typst/Orbit Ask view for when an Ask thread is opened as a normal Tab
/// or normal Orbit Split Pane. 100% self-contained with zero legacy Ohm chrome dependencies.
struct OrbitAskTabView: View {
    /// Optional independent thread binding (used by the Companion Ask Drawer so it never collides
    /// with the full Ask tab's `ask.selectedThreadID`).
    var boundThreadID: Binding<UUID?>? = nil
    var isDrawerPresented: Bool = false
    var isSourcePickerPresented: Binding<Bool>? = nil
    var onOpenSettings: ((BrowserSettingsDestination?) -> Void)? = nil
    var onExpandToFullTab: (() -> Void)? = nil
    var onDockToSidebar: ((UUID) -> Void)? = nil
    var onCloseDrawer: (() -> Void)? = nil

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    var body: some View {
        Group {
            if let ask = ohm?.intelligence?.ask {
                OrbitAskTabContent(
                    ask: ask,
                    boundThreadID: boundThreadID,
                    isDrawerPresented: isDrawerPresented,
                    externalSourcePickerPresented: isSourcePickerPresented,
                    onOpenSettings: onOpenSettings,
                    onExpandToFullTab: onExpandToFullTab,
                    onDockToSidebar: onDockToSidebar,
                    onCloseDrawer: onCloseDrawer
                )
            } else {
                VStack(spacing: 6) {
                    Text("Ask unavailable")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.primary)
                    Text("Ask isn’t available in a private window.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { if onCloseDrawer == nil { Color(nsColor: .textBackgroundColor) } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard let ask = ohm?.activate().ask, ask.providers.isEmpty else { return }
            await ask.refreshProviders()
        }
        .accessibilityIdentifier("orbit-ask-tab")
    }
}

// MARK: - Tab Content

private struct OrbitAskTabContent: View {
    static let readingWidth: CGFloat = 740
    private static let defaultThreadSidebarWidth: Double = 248
    private static let threadSidebarWidthRange: ClosedRange<Double> = 190...440

    let ask: AskSessionStore
    let boundThreadID: Binding<UUID?>?
    let isDrawerPresented: Bool
    let externalSourcePickerPresented: Binding<Bool>?
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onExpandToFullTab: (() -> Void)?
    let onDockToSidebar: ((UUID) -> Void)?
    let onCloseDrawer: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isComposerFocused: Bool
    @State private var showsStop = false
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @State private var chosen: [AskSource] = []
    @State private var reading = false
    @State private var sourceError = false
    @State private var changedSources: [String] = []
    @State private var localShowsSourcePicker = false
    @AppStorage("orbit.ask.showsThreadSidebar") private var showsThreadSidebar = true
    @AppStorage("orbit.ask.threadSidebarWidth") private var storedThreadSidebarWidth: Double = 248
    @State private var isDropTargeted = false
    @State private var recentlySettledID: UUID?
    @State private var undoClearTask: Task<Void, Never>?
    @State private var surfaceID = UUID()
    @State private var searchEngine = OrbitPaletteSearchEngine()
    @State private var selectedHybridRowID: String? = nil
    @State private var hoveredHybridRowID: String? = nil
    @State private var hybridModeOverride: Bool? = nil

    private var effectiveThreadSidebarWidth: CGFloat {
        CGFloat(
            min(
                Self.threadSidebarWidthRange.upperBound,
                max(Self.threadSidebarWidthRange.lowerBound, storedThreadSidebarWidth)
            )
        )
    }

    private var isDrawer: Bool { onCloseDrawer != nil }

    private var visibleThreadID: UUID? {
        guard !isDrawer || isDrawerPresented else { return nil }
        return activeThreadID
    }

    private var showsSourcePicker: Bool {
        get { externalSourcePickerPresented?.wrappedValue ?? localShowsSourcePicker }
        nonmutating set {
            if let externalSourcePickerPresented {
                externalSourcePickerPresented.wrappedValue = newValue
            } else {
                localShowsSourcePicker = newValue
            }
        }
    }

    private func comparisonStatus(_ sources: [AskSource], turn: BrowserAskTurn) -> some View {
        Group {
            if !changedSources.isEmpty {
                Label("Sources changed or unavailable", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(.secondary).help(changedSources.joined(separator: "\n"))
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task(id: [turn.id, model?.browser.shownTab?.id, isDrawerPresented ? thread?.id : nil]) {
            changedSources = []
            guard isDrawerPresented || onCloseDrawer == nil else { return }
            for source in sources {
                let current = await model?.readSources([source])?.first
                if Task.isCancelled { return }
                if current?.excerpt != source.excerpt { changedSources.append(source.title) }
            }
        }
    }

    /// Single T3-style `+` menu consolidating files, workspace folder, `@tab` context, and multi-tab comparison.
    private var addContextMenu: some View {
        let isLocal = thread?.hostDeviceID == nil
        let attached = ask.attachedPage(for: thread?.id)
        return Menu {
            if isLocal {
                Button(action: chooseAttachments) {
                    Label("Attach Files…", systemImage: "paperclip")
                }
                Button(action: chooseWorkspaceFolder) {
                    Label(
                        thread?.workspaceName == nil ? "Bind Workspace Folder…" : "Change Workspace Folder…",
                        systemImage: "folder.badge.plus")
                }
                if let path = thread?.workspacePath {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([
                            URL(fileURLWithPath: path, isDirectory: true)
                        ])
                    } label: {
                        Label("Reveal Folder in Finder", systemImage: "arrow.up.forward.square")
                    }
                    Button(role: .destructive) {
                        if let id = thread?.id { ask.setWorkspace(nil, for: id) }
                    } label: {
                        Label("Clear Workspace Folder", systemImage: "xmark.circle")
                    }
                }
                if let activePage = currentWebPageContext {
                    Divider()
                    Button {
                        ask.setAttachedPage(attached == nil ? activePage : nil, for: thread?.id)
                    } label: {
                        Label(
                            attached == nil ? "Attach Active Tab (@tab)" : "Detach Active Tab",
                            systemImage: attached == nil ? "globe" : "xmark.circle")
                    }
                } else if !openAttachablePages.isEmpty {
                    Divider()
                    Menu {
                        if attached != nil {
                            Button(role: .destructive) {
                                ask.setAttachedPage(nil, for: thread?.id)
                            } label: {
                                Label("Detach Current Tab", systemImage: "xmark.circle")
                            }
                            Divider()
                        }
                        ForEach(openAttachablePages, id: \.id) { item in
                            Button {
                                ask.setAttachedPage(item.context, for: thread?.id)
                            } label: {
                                Label(
                                    item.title,
                                    systemImage: attached?.address == item.context.address ? "checkmark" : "globe")
                            }
                        }
                    } label: {
                        Label("Attach Tab (@tab)", systemImage: "globe")
                    }
                }
                if model != nil {
                    Button {
                        showsSourcePicker.toggle()
                    } label: {
                        Label("Compare Open Tabs…", systemImage: "rectangle.on.rectangle")
                    }
                }
            } else if thread?.workspacePath != nil {
                Button(role: .destructive) {
                    if let id = thread?.id { ask.setWorkspace(nil, for: id) }
                } label: {
                    Label("Clear Workspace Folder", systemImage: "xmark.circle")
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .disabled(reading || thread?.isRunning == true)
        .accessibilityLabel("Add Context")
        .help("Attach files, folder, or browser tab")
    }

    /// Slim removable chips shown above the composer when a tab, comparison source, or
    /// (when not already shown in the full-tab header) a workspace folder is attached.
    private var showsFolderInHeader: Bool {
        onCloseDrawer == nil && showsThreadSidebar && !(thread?.turns.isEmpty ?? true) && thread?.workspaceName != nil
    }

    @ViewBuilder
    private var activeContextStrip: some View {
        let attachedPage = ask.attachedPage(for: thread?.id)
        let workspaceName = showsFolderInHeader ? nil : thread?.workspaceName
        if attachedPage != nil || workspaceName != nil || !chosen.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if let workspaceName {
                        HStack(spacing: 4) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 10))
                            Text(verbatim: workspaceName)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 150)
                            if thread?.isRunning != true {
                                Button {
                                    if let id = thread?.id { ask.setWorkspace(nil, for: id) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    if let attachedPage {
                        HStack(spacing: 4) {
                            Text("@tab")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.accentColor)
                            Text(verbatim: attachedPage.displayTitle)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 180)
                            Button {
                                ask.setAttachedPage(nil, for: thread?.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Color.accentColor.opacity(0.10), in: Capsule())
                    }
                    ForEach(chosen) { source in
                        Button {
                            chosen.removeAll { $0.id == source.id }
                            sourceError = false
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "globe")
                                    .font(.system(size: 10))
                                Text(verbatim: source.title)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                                    .frame(maxWidth: 140)
                                Image(systemName: "xmark")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(reading)
                        .help("Remove from comparison without closing this tab")
                    }
                }
            }
            .frame(maxWidth: Self.readingWidth)
        }
    }

    private var openAttachablePages: [(id: UUID, title: String, context: BrowserAskPageContext)] {
        guard let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace
        else { return [] }
        return space.tabs.models.compactMap { tab in
            guard tab.nativeView == nil, !tab.isStartPage,
                let page = model.askPage(tab.id),
                let ctx = BrowserAskPageContext(page: page)
            else { return nil }
            let title = ctx.displayTitle.isEmpty ? tab.displayTitle : ctx.displayTitle
            return (tab.id, title, ctx)
        }
    }

    private var currentWebPageContext: BrowserAskPageContext? {
        guard let model, let tabID = model.browser.shownTab?.id,
            let page = model.askPage(tabID)
        else { return nil }
        return BrowserAskPageContext(page: page)
    }

    private func chooseWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose Workspace Folder")
        panel.prompt = String(localized: "Select Folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let current = thread?.workspacePath {
            panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let selectedPath = url.path
        Task {
            let approved = await OhmWorkspaceService().approveUserSelectedFolder(selectedPath)
            await MainActor.run {
                guard let approved else { return }
                let active = ensureActiveThread()
                ask.setWorkspace(approved, for: active.id)
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !reading, thread?.hostDeviceID == nil else { return false }
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? =
                        if let data = item as? Data {
                            URL(dataRepresentation: data, relativeTo: nil)
                        } else {
                            item as? URL
                        }
                    guard let url, url.isFileURL else { return }
                    Task { @MainActor in attach([url]) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                handled = true
                provider.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage,
                        let tiff = image.tiffRepresentation,
                        let rep = NSBitmapImageRep(data: tiff),
                        let png = rep.representation(using: .png, properties: [:])
                    else { return }
                    let folder = FileManager.default.temporaryDirectory
                        .appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
                    let file = folder.appending(path: "Dropped Image.png")
                    guard
                        (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true))
                            != nil,
                        (try? png.write(to: file)) != nil
                    else { return }
                    Task { @MainActor in attach([file]) }
                }
            }
        }
        return handled
    }

    private var attachments: [BrowserAskAttachment] { ask.attachments(for: thread?.id) }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { file in
                    HStack(spacing: 4) {
                        Image(systemName: file.symbolName).font(.system(size: 10.5))
                        Text(verbatim: file.filename).lineLimit(1).truncationMode(.middle).frame(maxWidth: 160)
                        Button {
                            ask.setAttachments(attachments.filter { $0.id != file.id }, for: thread?.id)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("Remove \(file.filename)")
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
        }
        .frame(maxWidth: Self.readingWidth)
    }

    private func attach(_ urls: [URL]) {
        let known = Set(attachments.map(\.path))
        let added = urls.filter { !known.contains($0.path) }.map { BrowserAskAttachment(fileURL: $0) }
        ask.setAttachments(attachments + added, for: thread?.id)
    }

    private func chooseAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Attach")
        guard panel.runModal() == .OK else { return }
        attach(panel.urls)
    }

    /// Pastes into the composer: copied files and images become attachments,
    /// an image saved as a PNG in a scratch folder, and text pastes as text.
    private func paste() {
        let board = NSPasteboard.general
        if let files = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL], !files.isEmpty
        {
            attach(files)
        } else if board.string(forType: .string) == nil,
            let image = board.data(forType: .png)
                ?? board.data(forType: .tiff).flatMap({
                    NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
                })
        {
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "Ohm Ask Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
            let file = folder.appending(path: "Pasted Image.png")
            guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
                (try? image.write(to: file)) != nil
            else { return }
            attach([file])
        } else {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        }
    }

    private var sourcePickerPopover: some View {
        let openSources = model?.browser.shownSpace?.tabs.models.compactMap { model?.askSource($0.id) } ?? []
        return VStack(alignment: .leading, spacing: 2) {
            if chosen.isEmpty, let turn = thread?.turns.last, !turn.state.isRunning,
                let sources = turn.attachedPage?.sources, !sources.isEmpty
            {
                Button {
                    chosen = sources
                    sourceError = false
                    showsSourcePicker = false
                    isComposerFocused = true
                    if trimmedPrompt.isEmpty { ask.setDraft(turn.prompt, for: thread?.id) }
                } label: {
                    Label("Edit Compared Tabs", systemImage: "pencil")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

                Button {
                    chosen = sources
                    showsSourcePicker = false
                    ask.setDraft(turn.prompt, for: thread?.id)
                    submitOrStop()
                } label: {
                    Label("Refresh Comparison", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(!trimmedPrompt.isEmpty || ask.sendBlocker(in: thread) != nil)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

                Divider().padding(.vertical, 4)
            }

            if openSources.isEmpty {
                Text("No open web pages to compare")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                let sourceRows = VStack(alignment: .leading, spacing: 2) {
                    ForEach(openSources) { source in
                        let picked = chosen.contains { $0.id == source.id }
                        Button {
                            sourceError = false
                            if picked {
                                chosen.removeAll { $0.id == source.id }
                            } else if chosen.count < 6 {
                                chosen.append(source)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: picked ? "checkmark" : "rectangle.on.rectangle")
                                    .font(.system(size: 11, weight: picked ? .semibold : .regular))
                                    .foregroundStyle(picked ? Color.accentColor : Color.secondary)
                                    .frame(width: 14)
                                Text(verbatim: source.title)
                                    .font(.system(size: 12.5))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!picked && chosen.count >= 6)
                    }
                }
                ViewThatFits(in: .vertical) {
                    sourceRows
                    ScrollView {
                        sourceRows
                    }
                    .frame(maxHeight: 220)
                }
            }

            if !chosen.isEmpty {
                Divider().padding(.vertical, 4)
                Button {
                    chosen = []
                    sourceError = false
                    showsSourcePicker = false
                } label: {
                    Label("Clear Tabs", systemImage: "xmark")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
        .font(.system(size: 12.5))
        .padding(8)
        .frame(width: 260)
    }

    private var activeThreadID: UUID? {
        if let boundThreadID {
            return boundThreadID.wrappedValue
        }
        return ask.selectedThreadID
    }

    private func selectThread(_ id: UUID?) {
        if let boundThreadID {
            boundThreadID.wrappedValue = id
            if let id { ask.markRead(id) }
        } else {
            ask.selectThread(id)
        }
    }

    private func settleWithUndo(_ id: UUID) {
        let wasSelected = activeThreadID == id
        guard ask.settleThread(id) else { return }
        if wasSelected {
            let layout = AskSidebarRowLayoutStore.shared.layout
            let buckets = ask.triageBuckets(workingShelfEnabled: layout.workingShelfEnabled)
            let nextID = buckets.pinned.first?.id ?? buckets.active.first?.id ?? buckets.working.first?.id
            selectThread(nextID)
        }
        recentlySettledID = id
        undoClearTask?.cancel()
        undoClearTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled && recentlySettledID == id {
                withAnimation(.easeOut(duration: 0.18)) {
                    recentlySettledID = nil
                }
            }
        }
    }

    private func undoSettle() {
        guard let id = recentlySettledID else { return }
        undoClearTask?.cancel()
        ask.unsettleThread(id)
        selectThread(id)
        withAnimation(.easeOut(duration: 0.16)) {
            recentlySettledID = nil
        }
    }

    private func ensureActiveThread() -> BrowserAskThread {
        if let thread { return thread }
        let created = ask.startThread(select: boundThreadID == nil)
        if let boundThreadID {
            ask.bindThread(created.id, toTab: model?.browser.shownTab?.id, spaceID: model?.browser.shownSpace?.id)
            boundThreadID.wrappedValue = created.id
        }
        return created
    }

    private var thread: BrowserAskThread? {
        if let id = activeThreadID {
            return ask.thread(id)
        }
        return boundThreadID == nil ? ask.selectedThread : nil
    }
    private var host: BrowserAskHost? { ask.host(of: thread) }
    private var hasOnlineLinkedMac: Bool {
        ask.hosts.contains { !$0.isLocal && $0.isReachable }
    }

    private var draftText: String {
        ask.draft(for: thread?.id)
    }

    private var trimmedPrompt: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var draftBinding: Binding<String> {
        Binding(
            get: { ask.draft(for: thread?.id) },
            set: { ask.setDraft($0, for: thread?.id) }
        )
    }

    private var isUniversalNewTab: Bool {
        !isDrawer && (thread?.turns.isEmpty ?? true)
    }

    private var favoriteTabs: [TabStateModel] {
        guard isUniversalNewTab, trimmedPrompt.isEmpty, let model, !model.selectedSpaceIsLocked else { return [] }
        return Array((model.browser.shownSpace?.shownPins ?? []).prefix(6))
    }

    private var hasAskContext: Bool {
        !attachments.isEmpty || !chosen.isEmpty || ask.attachedPage(for: thread?.id) != nil
            || thread?.workspacePath != nil
    }

    private var activeProviderAndModelTitle: (providerID: String?, symbol: String, modelLabel: String) {
        let providerID = thread?.providerID ?? ask.defaultProviderID
        let modelID = thread?.modelID ?? ask.defaultModelID
        let provider = ask.provider(providerID)
        let model = provider?.models.first { $0.id == modelID } ?? provider?.defaultModel
        let label = model?.title ?? provider?.title ?? "Ask"
        return (provider?.id ?? providerID, provider?.symbol ?? "cpu", label)
    }

    private struct HybridOmniboxRow: Identifiable {
        enum Action {
            case ask
            case copyText(String)
            case switchToTab(UUID)
            case switchToSpace(UUID, CommitPalettePick)
            case commitDirect(CommitPalettePick)
            case commitPick(CommitPalettePick, fallbackInput: String)
            case openAddress(String)
        }

        let id: String
        let title: String
        let trailingLabel: String?
        let symbol: String
        let faviconData: Data?
        let isAsk: Bool
        let kind: PaletteRowKind?
        let action: Action

        var submitSymbol: String {
            switch action {
            case .ask: "arrow.up"
            case .copyText: "doc.on.doc"
            case .openAddress, .commitPick, .commitDirect:
                kind == .search || kind == .searchSuggestion ? "magnifyingglass" : "arrow.up.right"
            case .switchToTab, .switchToSpace: "arrow.up.right"
            }
        }

        var submitAccessibilityLabel: String {
            switch action {
            case .ask: "Ask"
            case .copyText: "Copy"
            case .openAddress, .commitPick, .commitDirect:
                kind == .search || kind == .searchSuggestion ? "Search" : "Open"
            case .switchToTab, .switchToSpace: "Switch"
            }
        }
    }

    private var showsHybridResults: Bool {
        isUniversalNewTab && !trimmedPrompt.isEmpty
    }

    private var hybridOmniboxRows: [HybridOmniboxRow] {
        guard showsHybridResults else { return [] }
        let query = trimmedPrompt
        let meta = activeProviderAndModelTitle
        let askRow = HybridOmniboxRow(
            id: "hybrid-ask",
            title: query,
            trailingLabel: "Ask · \(meta.modelLabel)",
            symbol: meta.symbol,
            faviconData: nil,
            isAsk: true,
            kind: nil,
            action: .ask
        )

        var navRows: [HybridOmniboxRow] = []
        if let model, searchEngine.lastQueryText == query {
            let favicons = model.browser.core.state.favicons
            for ranked in searchEngine.rankedRows {
                guard let mapped = mapHybridRow(ranked, favicons: favicons) else { continue }
                if !navRows.contains(where: { $0.id == mapped.id }) {
                    navRows.append(mapped)
                }
                if navRows.count >= 5 { break }
            }
        }

        if navRows.isEmpty {
            let isAddress = OrbitNewTabOmniboxRouter.looksLikeAddress(query)
            navRows.append(
                HybridOmniboxRow(
                    id: "hybrid-fallback-\(query)",
                    title: query,
                    trailingLabel: isAddress ? String(localized: "Open") : String(localized: "Search"),
                    symbol: isAddress ? "globe" : "magnifyingglass",
                    faviconData: nil,
                    isAsk: false,
                    kind: isAddress ? .openAddress : .search,
                    action: .openAddress(query)
                )
            )
        }

        let preferAsk = OrbitNewTabOmniboxRouter.prefersAskByDefault(
            prompt: query,
            topKind: navRows.first?.kind,
            hasAskContext: hasAskContext,
            override: hybridModeOverride
        )

        if preferAsk {
            return [askRow] + Array(navRows.prefix(5))
        } else {
            var rows = Array(navRows.prefix(5))
            rows.insert(askRow, at: min(1, rows.count))
            return Array(rows.prefix(6))
        }
    }

    private var highlightedHybridRow: HybridOmniboxRow? {
        let rows = hybridOmniboxRows
        guard !rows.isEmpty else { return nil }
        if let selectedHybridRowID, let matched = rows.first(where: { $0.id == selectedHybridRowID }) {
            return matched
        }
        return rows[0]
    }

    private var canSend: Bool {
        if let row = highlightedHybridRow, !row.isAsk { return true }
        return (!trimmedPrompt.isEmpty || !chosen.isEmpty || !attachments.isEmpty) && !reading
            && ask.sendBlocker(in: thread) == nil
    }

    private func mapHybridRow(_ ranked: PaletteRankedRow, favicons: FaviconAssets) -> HybridOmniboxRow? {
        let row = ranked.row
        let faviconData =
            row.tabID.flatMap { favicons.icon(of: $0)?.data }
            ?? row.iconTabIDs.lazy.compactMap { favicons.icon(of: $0)?.data }.first
        let host = row.address.flatMap { URL(string: $0)?.host() }.map {
            $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0
        }

        switch row.kind {
        case .calculation:
            guard case .paletteCopyMove(let copy) = ranked.primary.move else { return nil }
            return HybridOmniboxRow(
                id: ranked.id,
                title: row.title,
                trailingLabel: String(localized: "Copy"),
                symbol: "equal",
                faviconData: nil,
                isAsk: false,
                kind: row.kind,
                action: .copyText(copy.text)
            )
        case .space:
            guard case .paletteSpaceMove(let spaceMove) = ranked.primary.move else { return nil }
            return HybridOmniboxRow(
                id: ranked.id,
                title: row.title,
                trailingLabel: String(localized: "Space"),
                symbol: "square.stack",
                faviconData: nil,
                isAsk: false,
                kind: row.kind,
                action: .switchToSpace(spaceMove.spaceID, spaceMove.commit)
            )
        case .tab, .pinnedTab, .savedTab:
            guard let tabID = row.tabID else { return nil }
            return HybridOmniboxRow(
                id: ranked.id,
                title: row.title.isEmpty ? (host ?? "Tab") : row.title,
                trailingLabel: host ?? String(localized: "Tab"),
                symbol: "globe",
                faviconData: faviconData,
                isAsk: false,
                kind: row.kind,
                action: .switchToTab(tabID)
            )
        case .archivedTab:
            guard case .paletteCommitMove(let commitMove) = ranked.primary.move else { return nil }
            return HybridOmniboxRow(
                id: ranked.id,
                title: row.title,
                trailingLabel: host ?? (row.subtitle.isEmpty ? nil : row.subtitle),
                symbol: "archivebox",
                faviconData: faviconData,
                isAsk: false,
                kind: row.kind,
                action: .commitDirect(commitMove.commit)
            )
        case .openAddress, .search, .searchSuggestion, .history:
            let fallbackInput = row.address ?? row.title
            let symbol: String =
                switch row.kind {
                case .openAddress: "globe"
                case .history: "clock"
                default: "magnifyingglass"
                }
            let trailing: String? =
                switch row.kind {
                case .openAddress: String(localized: "Open")
                case .history: host
                default: String(localized: "Search")
                }
            let action: HybridOmniboxRow.Action =
                if case .paletteCommitMove(let commitMove) = ranked.primary.move {
                    .commitPick(commitMove.commit, fallbackInput: fallbackInput)
                } else {
                    .openAddress(fallbackInput)
                }
            return HybridOmniboxRow(
                id: ranked.id,
                title: row.title,
                trailingLabel: trailing,
                symbol: symbol,
                faviconData: faviconData,
                isAsk: false,
                kind: row.kind,
                action: action
            )
        default:
            return nil
        }
    }

    private func scheduleHybridSearch(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isUniversalNewTab, !trimmed.isEmpty, let model, let space = model.browser.shownSpace else {
            searchEngine.clear()
            return
        }
        let isLikelyAsk =
            hasAskContext || trimmed.contains("\n") || trimmed.count > 80
            || OrbitNewTabOmniboxRouter.prefersAskByDefault(
                prompt: trimmed,
                topKind: nil,
                hasAskContext: hasAskContext,
                override: hybridModeOverride
            )
        let origin = PaletteOrigin(
            windowID: model.browser.windowID,
            spaceID: space.id,
            tabID: model.browser.shownTab?.id,
            pageID: nil,
            surface: .location
        )
        searchEngine.query(
            text: trimmed,
            origin: origin,
            core: model.browser.core,
            allowsCompletion: false,
            allowsRemoteSuggestions: !isLikelyAsk
        )
    }

    private func executeHybridRow(_ row: HybridOmniboxRow) {
        switch row.action {
        case .ask:
            submitAsk()
        case .copyText(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            model?.chrome.showNotice(BrowserNotice(message: "Copied \(text)", systemImage: "doc.on.doc"))
            ask.setDraft("", for: thread?.id)
        case .switchToTab(let tabID):
            ask.setDraft("", for: thread?.id)
            model?.browser.selectTab(tabID)
            model?.pages.select()
            model?.paletteDidCommit()
        case .switchToSpace(let spaceID, let commit):
            ask.setDraft("", for: thread?.id)
            model?.browser.selectSpace(spaceID)
            _ = try? model?.browser.core.send(commit)
            if let model {
                model.pages.selectSpace(accessController: model.spaceAccess)
                model.paletteDidCommit()
            }
        case .commitDirect(let commit):
            ask.setDraft("", for: thread?.id)
            _ = try? model?.browser.core.send(commit)
            model?.pages.select()
            model?.paletteDidCommit()
        case .commitPick(let commit, let fallbackInput):
            ask.setDraft("", for: thread?.id)
            if let model, model.browser.shownTab != nil, (try? model.browser.core.send(commit)) != nil {
                model.pages.select()
                model.paletteDidCommit()
            } else {
                navigateInCurrentTab(fallbackInput)
            }
        case .openAddress(let input):
            navigateInCurrentTab(input)
        }
        selectedHybridRowID = nil
        hoveredHybridRowID = nil
        hybridModeOverride = nil
    }

    private func navigateInCurrentTab(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let model else { return }
        ask.setDraft("", for: thread?.id)
        if model.browser.shownTab == nil {
            _ = model.browser.openNewTab()
        }
        if model.browser.navigateSelectedTab(to: trimmed) {
            model.pages.select()
            model.paletteDidCommit()
        } else if let resolved = try? model.browser.core.query(
            ResolveAddress(
                workspaceID: model.browser.family.workspaceID,
                spaceID: model.browser.shownSpace?.id,
                input: trimmed
            )
        ), let urlString = resolved.url, let url = URL(string: urlString) {
            _ = model.browser.openNewTab(url: url)
            model.pages.select()
            model.paletteDidCommit()
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let canShowSidebar = onCloseDrawer == nil && proxy.size.width >= 720
            let sidebarVisible = canShowSidebar && showsThreadSidebar
            let sidebarWidth: CGFloat = sidebarVisible ? effectiveThreadSidebarWidth : 0
            let mainWidth = max(0, proxy.size.width - sidebarWidth)
            let width = min(mainWidth, Self.readingWidth + 2 * OrbitTokens.inset)
            let isCenteredEmpty = onCloseDrawer == nil && (thread?.turns.isEmpty ?? true)
            let sidebarAnimation: Animation? =
                reduceMotion ? nil : (sidebarVisible ? OrbitTokens.sidebarOpenSpring : OrbitTokens.sidebarCloseSpring)

            HStack(spacing: 0) {
                if onCloseDrawer == nil {
                    OrbitAskThreadSidebar(
                        ask: ask,
                        selectedThreadID: activeThreadID,
                        recentlySettledID: recentlySettledID,
                        onSelect: { id in
                            selectThread(id)
                            isComposerFocused = true
                        },
                        onSettle: { id in
                            settleWithUndo(id)
                        },
                        onUndoSettle: {
                            undoSettle()
                        },
                        onNewThread: { hostID, workspacePath in
                            let created = ask.startThread(
                                on: hostID, workspacePath: workspacePath, select: boundThreadID == nil)
                            selectThread(created.id)
                            isComposerFocused = true
                        }
                    )
                    .frame(width: effectiveThreadSidebarWidth)
                    .frame(maxHeight: .infinity)
                    .offset(x: sidebarVisible ? 0 : -12)
                    .opacity(sidebarVisible ? 1 : 0)
                    .overlay(alignment: .trailing) {
                        if sidebarVisible {
                            Rectangle()
                                .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                                .frame(width: 0.5)
                                .overlay {
                                    OrbitSidebarResizeHandle(
                                        width: $storedThreadSidebarWidth,
                                        range: Self.threadSidebarWidthRange,
                                        defaultWidth: Self.defaultThreadSidebarWidth,
                                        invertDelta: false
                                    )
                                }
                                .zIndex(1)
                        }
                    }
                    .frame(width: sidebarWidth, alignment: .leading)
                    .clipped()
                    .allowsHitTesting(sidebarVisible)
                    .accessibilityHidden(!sidebarVisible)
                }

                VStack(spacing: 0) {
                    header(showsSidebarToggle: canShowSidebar)
                        .frame(maxWidth: .infinity)
                    if !isDrawer {
                        Rectangle()
                            .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                            .frame(height: 0.5)
                    }
                    if isCenteredEmpty {
                        ZStack(alignment: .bottomLeading) {
                            VStack(spacing: 14) {
                                Spacer(minLength: 0)
                                if let contextLabel = thread?.workspaceName {
                                    Label(contextLabel, systemImage: "folder")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                } else if let host, !host.isLocal {
                                    Label(host.name, systemImage: host.symbol)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }
                                composerBar.frame(width: width)
                                if !favoriteTabs.isEmpty, let model {
                                    OrbitStartFavoritesGrid(tabs: favoriteTabs, model: model)
                                        .frame(maxWidth: width)
                                        .padding(.top, 6)
                                }
                                Spacer(minLength: 0)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            sourcePickerOverlay(
                                leading: max(OrbitTokens.inset, (mainWidth - width) / 2 + OrbitTokens.inset),
                                bottom: 18)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ZStack(alignment: .bottomLeading) {
                            transcriptArea(width: width).frame(width: width).frame(maxHeight: .infinity)
                            sourcePickerOverlay(leading: OrbitTokens.inset, bottom: 6)
                        }
                        .frame(width: width)
                        .frame(maxHeight: .infinity)
                        if let thread, let pending = OrbitAskHandoffRow.pendingTransition(for: thread, ask: ask) {
                            OrbitAskHandoffRow(
                                from: pending.from,
                                to: pending.to,
                                isPending: true,
                                hairlineColor: OrbitTokens.hairlineDivider(for: colorScheme)
                            )
                            .padding(.horizontal, OrbitTokens.inset)
                            .frame(width: width)
                        }
                        composerBar.frame(width: width)
                    }
                }
                .frame(width: mainWidth, height: proxy.size.height)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(sidebarAnimation, value: sidebarVisible)
            .background {
                if onCloseDrawer == nil {
                    let isDark = (colorScheme == .dark)
                    let spaceTint = OrbitWindowBackgroundView.spaceTint(for: model)
                    let washColor =
                        spaceTint?.opacity(isDark ? 0.11 : 0.08)
                        ?? OrbitTokens.emptyCanvasTint(for: colorScheme)
                    ZStack {
                        if isUniversalNewTab {
                            Color(nsColor: .windowBackgroundColor).opacity(isDark ? 0.72 : 0.84)
                            RadialGradient(
                                colors: [washColor, .clear],
                                center: .top,
                                startRadius: 20,
                                endRadius: 520
                            )
                            .transition(.opacity)
                        } else {
                            Color(nsColor: .textBackgroundColor)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: isUniversalNewTab)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: spaceTint)
                }
            }
            .onExitCommand {
                if showsSourcePicker {
                    showsSourcePicker = false
                }
            }
        }
        .onChange(of: visibleThreadID, initial: true) { _, viewedID in
            ask.setViewedThread(viewedID, forSurface: surfaceID)
        }
        .onChange(of: model?.chrome.startPageFocusRequest) { _, _ in
            guard !isDrawer else { return }
            selectThread(nil)
            showsSourcePicker = false
            selectedHybridRowID = nil
            hoveredHybridRowID = nil
            hybridModeOverride = nil
            isComposerFocused = true
        }
        .onChange(of: draftText) { _, newValue in
            selectedHybridRowID = nil
            hoveredHybridRowID = nil
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                hybridModeOverride = nil
            }
            scheduleHybridSearch(for: newValue)
        }
        .onChange(of: isUniversalNewTab) { _, universal in
            if !universal {
                searchEngine.clear()
                selectedHybridRowID = nil
                hoveredHybridRowID = nil
                hybridModeOverride = nil
            } else {
                scheduleHybridSearch(for: draftText)
            }
        }
        .onDisappear {
            ask.setViewedThread(nil, forSurface: surfaceID)
            searchEngine.cancel()
        }
        .onChange(of: thread?.hostDeviceID) {
            chosen = []
            sourceError = false
        }
        .task(id: thread?.id) {
            chosen = []
            sourceError = false
            showsSourcePicker = false
            if let id = thread?.id {
                await ask.refreshMemoryReceipts(in: id)
            }
            if onCloseDrawer == nil || isDrawerPresented {
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled && (onCloseDrawer == nil || isDrawerPresented) {
                    isComposerFocused = true
                }
            }
        }
        .onAppear {
            if onCloseDrawer == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    isComposerFocused = true
                }
            }
        }
        .onChange(of: isDrawerPresented, initial: true) { _, presented in
            guard onCloseDrawer != nil else { return }
            if presented {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    if isDrawerPresented { isComposerFocused = true }
                }
            } else {
                isComposerFocused = false
            }
        }
        .task(id: thread?.runningTurn?.id) {
            showsStop = false
            guard thread?.isRunning == true else { return }
            try? await Task.sleep(for: .milliseconds(350))
            showsStop = !Task.isCancelled
        }
    }

    @ViewBuilder
    private func sourcePickerOverlay(leading: CGFloat, bottom: CGFloat) -> some View {
        if showsSourcePicker {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { showsSourcePicker = false }
            sourcePickerPopover
                .orbitFloatCard(cornerRadius: OrbitTokens.peekCornerRadius, colorScheme: colorScheme)
                .padding(.leading, leading)
                .padding(.bottom, bottom)
                .transition(.orbitFluidPop(anchor: .bottomLeading))
        }
    }

    private func header(showsSidebarToggle: Bool) -> some View {
        let sidebarVisible = showsSidebarToggle && showsThreadSidebar
        return HStack(spacing: 8) {
            if showsSidebarToggle {
                Button("Toggle Threads", systemImage: "sidebar.left") {
                    withAnimation(
                        reduceMotion
                            ? nil
                            : (showsThreadSidebar ? OrbitTokens.sidebarCloseSpring : OrbitTokens.sidebarOpenSpring)
                    ) { showsThreadSidebar.toggle() }
                }
                .fixedSize()
                .help(showsThreadSidebar ? "Hide Threads Sidebar" : "Show Threads Sidebar")
            }
            if !sidebarVisible {
                threadSwitcherMenu
                    .layoutPriority(0)
            } else if let thread, !thread.turns.isEmpty {
                HStack(spacing: 6) {
                    Text(verbatim: thread.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let workspaceName = thread.workspaceName {
                        Menu {
                            if thread.hostDeviceID == nil {
                                Button(action: chooseWorkspaceFolder) {
                                    Label("Change Folder…", systemImage: "folder.badge.plus")
                                }
                                if let path = thread.workspacePath {
                                    Button {
                                        NSWorkspace.shared.activateFileViewerSelecting([
                                            URL(fileURLWithPath: path, isDirectory: true)
                                        ])
                                    } label: {
                                        Label("Reveal in Finder", systemImage: "arrow.up.forward.square")
                                    }
                                }
                                Divider()
                            }
                            Button(role: .destructive) {
                                ask.setWorkspace(nil, for: thread.id)
                            } label: {
                                Label("Clear Folder", systemImage: "xmark.circle")
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "folder")
                                    .font(.system(size: 9.5))
                                Text(verbatim: workspaceName)
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background {
                                Capsule().fill(Color.primary.opacity(0.055))
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .disabled(thread.isRunning)
                    }
                }
            }
            Spacer(minLength: 8)
            if let thread, thread.canSettle || thread.isSettled {
                Button {
                    if thread.isSettled {
                        ask.unsettleThread(thread.id)
                    } else {
                        settleWithUndo(thread.id)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: thread.isSettled ? "checkmark.circle.fill" : "checkmark.circle")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(thread.isSettled ? "Settled" : "Settle")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(thread.isSettled ? Color.green : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(thread.isSettled ? 0.08 : 0.045))
                    }
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(thread.isSettled ? "Unsettle thread" : "Settle thread")
            }
            if let thread, thread.boundTabID != nil && (thread.isRunning || thread.leaseHeldByUser) {
                Button {
                    if thread.leaseHeldByUser {
                        ask.handBack(thread.id)
                    } else {
                        ask.takeOver(thread.id)
                    }
                } label: {
                    Text(thread.leaseHeldByUser ? "Resume" : "Take Over")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        }
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            if hasOnlineLinkedMac {
                OrbitAskHostMenu(
                    ask: ask,
                    selectedHostID: thread?.hostDeviceID,
                    isDisabled: thread?.isRunning == true
                ) { hostID in
                    let active = ensureActiveThread()
                    ask.setHost(hostID, for: active.id)
                }
                .fixedSize()
            }
            if onCloseDrawer == nil && !sidebarVisible {
                Button("New Thread", systemImage: "plus") {
                    let created = ask.startThread(select: boundThreadID == nil)
                    selectThread(created.id)
                    isComposerFocused = true
                }.fixedSize().help("New Thread").accessibilityIdentifier("orbit-ask-new-thread")
            }
            if let onDockToSidebar, let thread {
                Button("Dock to Sidebar", systemImage: "sidebar.right") {
                    onDockToSidebar(thread.id)
                }
                .fixedSize()
                .help("Dock to Sidebar")
                .accessibilityIdentifier("orbit-ask-dock-sidebar")
            }
            if let onExpandToFullTab {
                Button("Open as Full Tab", systemImage: "arrow.up.left.and.arrow.down.right", action: onExpandToFullTab)
                    .fixedSize().help("Open as Full Tab").accessibilityIdentifier("orbit-ask-drawer-expand")
            }
            if let onCloseDrawer {
                Button("Close Ask", systemImage: "xmark", action: onCloseDrawer)
                    .fixedSize().help("Close Ask Sidebar (⌥⌘A)").accessibilityIdentifier("orbit-ask-drawer-close")
            }
        }
        .buttonStyle(.borderless).labelStyle(.iconOnly)
        .foregroundStyle(.secondary)
        .padding(.horizontal, OrbitTokens.inset)
        .frame(height: OrbitTokens.topbarHeight)
    }

    private var threadSwitcherMenu: some View {
        Menu {
            Button {
                let created = ask.startThread(select: boundThreadID == nil)
                selectThread(created.id)
                isComposerFocused = true
            } label: {
                Label("New Thread", systemImage: "plus")
            }

            let buckets = ask.triageBuckets(
                workingShelfEnabled: AskSidebarRowLayoutStore.shared.layout.workingShelfEnabled)
            let activeList = buckets.pinned + buckets.active
            if !activeList.isEmpty {
                Divider()
                ForEach(activeList.prefix(15)) { item in
                    Button {
                        selectThread(item.id)
                    } label: {
                        Label(item.title, systemImage: item.id == thread?.id ? "checkmark" : "bubble.left")
                    }
                }
            }
            if !buckets.working.isEmpty {
                Divider()
                Section("Working (\(buckets.working.count))") {
                    ForEach(buckets.working.prefix(10)) { item in
                        Button {
                            selectThread(item.id)
                        } label: {
                            Label(
                                item.title,
                                systemImage: item.id == thread?.id ? "checkmark" : "ellipsis.circle"
                            )
                        }
                    }
                }
            }
            if !buckets.settled.isEmpty {
                Menu {
                    ForEach(buckets.settled.prefix(25)) { item in
                        Button {
                            selectThread(item.id)
                        } label: {
                            Label(item.title, systemImage: item.id == thread?.id ? "checkmark" : "checkmark.circle")
                        }
                    }
                } label: {
                    Label("Settled (\(buckets.settled.count))", systemImage: "checkmark.circle")
                }
            }

            if let thread {
                Divider()
                if thread.canSettle || thread.isSettled {
                    Button {
                        if thread.isSettled {
                            ask.unsettleThread(thread.id)
                        } else {
                            settleWithUndo(thread.id)
                        }
                    } label: {
                        Label(
                            thread.isSettled ? "Unsettle" : "Settle",
                            systemImage: thread.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle"
                        )
                    }
                }
                Button {
                    ask.togglePin(thread.id)
                } label: {
                    Label(thread.isPinned ? "Unpin" : "Pin", systemImage: thread.isPinned ? "pin.slash" : "pin")
                }
                Button(role: .destructive) {
                    ask.deleteThread(thread.id)
                } label: {
                    Label("Delete Thread", systemImage: "trash")
                }
            }
        } label: {
            let headerTitle: String = {
                guard let t = thread, !t.turns.isEmpty else { return "Ask" }
                let trimmed = t.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty || trimmed == "New Thread" ? "Ask" : trimmed
            }()
            Text(verbatim: headerTitle)
                .font(.system(size: OrbitTokens.prose, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("Ask conversations")
    }

    @ViewBuilder
    private var modelControls: some View {
        let providerID = thread?.providerID ?? ask.defaultProviderID
        let modelID = thread?.modelID ?? ask.defaultModelID
        let provider = ask.provider(providerID)
        let model = provider?.models.first { $0.id == modelID } ?? provider?.defaultModel
        let effortID = thread?.effortID ?? ask.defaultEffortID ?? model?.defaultEffortID
        let resolved = thread?.turns.last?.modelTitle
        let actual = model?.id == "default" ? provider?.models.first { $0.id == resolved } : nil
        let label = actual?.title ?? model?.title ?? provider?.title ?? "Model"

        HStack(spacing: 5) {
            Menu {
                ForEach(ask.providers) { p in
                    Section(p.title) {
                        if !p.isReady {
                            Label(p.readiness.title, systemImage: "exclamationmark.circle")
                        } else if p.id == "pi", p.models.count > 8 {
                            modelChoices(p.models.filter(\.isDefault), provider: p, selected: model?.id)
                            let groups = Dictionary(grouping: p.models.filter { !$0.isDefault }) {
                                String($0.id.prefix { $0 != "/" })
                            }
                            ForEach(groups.keys.sorted(), id: \.self) { group in
                                Menu {
                                    modelChoices(groups[group] ?? [], provider: p, selected: model?.id)
                                } label: {
                                    Label(group, systemImage: "folder")
                                }
                            }
                        } else {
                            modelChoices(p.models, provider: p, selected: model?.id)
                        }
                    }
                }
                Divider()
                Button {
                    Task { await ask.refreshProviders() }
                } label: {
                    Label("Refresh Agents", systemImage: "arrow.clockwise")
                }
                if let onOpenSettings {
                    Button {
                        onOpenSettings(.ask)
                    } label: {
                        Label("Providers Settings…", systemImage: "gearshape")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    OrbitProviderIcon(
                        providerID: provider?.id ?? providerID,
                        fallbackSymbol: provider?.symbol ?? "cpu",
                        size: 14
                    )
                    Text(verbatim: label)
                        .foregroundStyle(.primary.opacity(0.86))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .help("Change model")
            .accessibilityLabel("Model: \(label)")
            if let provider, provider.isReady, let model, model.efforts.count > 1,
                let effort = model.efforts.first(where: { $0.id == effortID })
            {
                let effortSelection = Binding<String>(
                    get: { effort.id },
                    set: { newID in
                        ask.setModel(
                            providerID: provider.id,
                            modelID: model.id,
                            effortID: newID,
                            for: ensureActiveThread().id
                        )
                    }
                )
                Menu {
                    ForEach(model.efforts) { level in
                        Button {
                            effortSelection.wrappedValue = level.id
                        } label: {
                            Label(
                                level.title,
                                systemImage: level.id == effort.id ? "checkmark" : "gauge.with.dots.needle.50percent")
                        }
                    }
                } label: {
                    Text(verbatim: effort.title)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .foregroundStyle(.secondary)
                .fixedSize()
                .help("Change reasoning effort")
                .accessibilityLabel("Reasoning effort: \(effort.title)")
            }
        }
        .font(.system(size: 12, weight: .medium)).lineLimit(1)
        .disabled(thread?.isRunning == true)
    }

    private func modelChoices(_ models: [BrowserAskModel], provider: BrowserAskProvider, selected: String?) -> some View
    {
        ForEach(models) { model in
            let chosen = provider.id == (thread?.providerID ?? ask.defaultProviderID) && model.id == selected
            Button {
                let active = ensureActiveThread()
                let effort = active.effortID.flatMap { id in model.efforts.first { $0.id == id } }
                ask.setModel(
                    providerID: provider.id, modelID: model.id,
                    effortID: effort?.id ?? model.defaultEffortID, for: active.id)
            } label: {
                if chosen {
                    Label(model.title, systemImage: "checkmark")
                } else {
                    Label {
                        Text(verbatim: model.title)
                    } icon: {
                        OrbitProviderIcon.menuImage(
                            providerID: provider.id,
                            fallbackSymbol: provider.symbol,
                            size: 14
                        )
                    }
                }
            }
        }
    }

    // MARK: - Transcript

    @ViewBuilder
    private func transcriptArea(width: CGFloat) -> some View {
        if let thread, !thread.turns.isEmpty {
            let opensAtTop = !thread.isRunning && thread.turns.count == 1
            let isCompact = onCloseDrawer != nil
            let bodySize: CGFloat = isCompact ? 13 : 14
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: isCompact ? 20 : 28) {
                    ForEach(Array(thread.turns.enumerated()), id: \.element.id) { index, turn in
                        VStack(alignment: .leading, spacing: isCompact ? 14 : 18) {
                            if index > 0,
                                let handoff = OrbitAskHandoffRow.transition(
                                    from: thread.turns[index - 1],
                                    to: turn,
                                    fallbackProviderID: thread.providerID ?? ask.defaultProviderID,
                                    ask: ask
                                )
                            {
                                OrbitAskHandoffRow(
                                    from: handoff.from,
                                    to: handoff.to,
                                    isPending: false,
                                    hairlineColor: OrbitTokens.hairlineDivider(for: colorScheme)
                                )
                            }
                            OrbitAskTurnView(
                                turn: turn,
                                isRemoteHost: thread.hostDeviceID != nil,
                                isCompact: isCompact,
                                bodyFontSize: bodySize,
                                answer: { approvalID, allowed, path in
                                    ask.answer(approvalID, allowed: allowed, chosenWorkspacePath: path)
                                },
                                takeOver: thread.boundTabID != nil ? { ask.takeOver(thread.id) } : nil,
                                retry: turn.id == thread.turns.last?.id ? { ask.retry(turn.id, in: thread.id) } : nil,
                                retryBlocker: ask.sendBlocker(in: thread),
                                allowAlways: thread.hostDeviceID == nil ? { ask.allowAlways($0) } : nil
                            )
                        }
                    }
                }
                .frame(width: max(0, width - 2 * OrbitTokens.inset), alignment: .leading)
                .padding(.horizontal, OrbitTokens.inset)
                .padding(.vertical, isCompact ? OrbitTokens.inset : 22)
            }
            .id(thread.id)
            .transaction { $0.animation = nil }
            .orbitScrollEdgeFade(top: 6, bottom: 16)
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(opensAtTop ? .top : .bottom, for: .initialOffset)
            .defaultScrollAnchor(opensAtTop ? .top : .bottom, for: .sizeChanges)
        } else {
            // Ultra-minimal empty canvas: zero redundant centered text; composer placeholder carries "Ask anything…" with live focus.
            VStack(spacing: 6) {
                if let workspaceName = thread?.workspaceName {
                    Text(verbatim: workspaceName)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Slim Bottom Composer

    private var composerBar: some View {
        VStack(spacing: 6) {
            if let blocker = ask.blocker(in: thread), blocker != .checking {
                HStack(spacing: 8) {
                    Text(verbatim: blocker.guidance ?? blocker.title)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if let onOpenSettings {
                        Button("Settings") { onOpenSettings(.ask) }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: Self.readingWidth)
            }

            activeContextStrip

            if let turn = thread?.turns.last, let sources = turn.attachedPage?.sources,
                thread?.hostDeviceID == nil, !turn.state.isRunning, chosen.isEmpty
            {
                comparisonStatus(sources, turn: turn).frame(maxWidth: Self.readingWidth)
            }
            if sourceError { Text("A tab changed or is unavailable. Choose tabs again.").font(.caption) }
            if !attachments.isEmpty { attachmentStrip }
            VStack(alignment: .leading, spacing: 10) {
                TextField(
                    isUniversalNewTab
                        ? "Search, enter URL, or ask…"
                        : ((thread?.turns.isEmpty ?? true) ? "Ask anything…" : "Follow up…"),
                    text: draftBinding,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: OrbitTokens.prose))
                .frame(minWidth: 0, maxWidth: .infinity)
                .lineLimit(1...5)
                .focused($isComposerFocused)
                .onSubmit(submitOrStop)
                .onKeyPress(.upArrow) {
                    guard showsHybridResults, !draftText.contains("\n"),
                        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
                    else { return .ignored }
                    let rows = hybridOmniboxRows
                    guard !rows.isEmpty else { return .ignored }
                    let current = selectedHybridRowID.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
                    let next = (current - 1 + rows.count) % rows.count
                    selectedHybridRowID = rows[next].id
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    guard showsHybridResults, !draftText.contains("\n"),
                        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
                    else { return .ignored }
                    let rows = hybridOmniboxRows
                    guard !rows.isEmpty else { return .ignored }
                    let current = selectedHybridRowID.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
                    let next = (current + 1) % rows.count
                    selectedHybridRowID = rows[next].id
                    return .handled
                }
                .onKeyPress(.tab) {
                    guard showsHybridResults, !hasAskContext else { return .ignored }
                    let currentIsAsk = highlightedHybridRow?.isAsk == true
                    hybridModeOverride = !currentIsAsk
                    selectedHybridRowID = nil
                    return .handled
                }

                if showsHybridResults {
                    let rows = hybridOmniboxRows
                    let activeRowID = highlightedHybridRow?.id
                    let meta = activeProviderAndModelTitle
                    Rectangle()
                        .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                        .frame(height: 0.5)
                    VStack(spacing: 2) {
                        ForEach(rows) { row in
                            let isSelected = row.id == activeRowID
                            let isHovered = hoveredHybridRowID == row.id
                            Button {
                                executeHybridRow(row)
                            } label: {
                                HStack(spacing: 9) {
                                    Group {
                                        if row.isAsk {
                                            OrbitProviderIcon(
                                                providerID: meta.providerID,
                                                fallbackSymbol: meta.symbol,
                                                size: 14
                                            )
                                        } else if let data = row.faviconData, let nsImage = NSImage(data: data) {
                                            Image(nsImage: nsImage)
                                                .resizable()
                                                .interpolation(.high)
                                                .aspectRatio(contentMode: .fit)
                                                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                                        } else {
                                            Image(systemName: row.symbol)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .frame(width: 16, height: 16)

                                    Text(verbatim: row.title)
                                        .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.84))
                                        .lineLimit(1)
                                        .truncationMode(.tail)

                                    Spacer(minLength: 8)

                                    if let trailing = row.trailingLabel, !trailing.isEmpty {
                                        Text(verbatim: trailing)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: 160, alignment: .trailing)
                                    }
                                    if isSelected {
                                        Text("↵")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 31)
                                .background {
                                    if isSelected || isHovered {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? OrbitTokens.activeTabFill(for: colorScheme)
                                                    : OrbitTokens.hoverFill(for: colorScheme)
                                            )
                                    }
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                hoveredHybridRowID =
                                    hovering ? row.id : (hoveredHybridRowID == row.id ? nil : hoveredHybridRowID)
                            }
                        }
                    }
                    Rectangle()
                        .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                        .frame(height: 0.5)
                }

                HStack(spacing: 8) {
                    if reading {
                        ProgressView().controlSize(.small)
                    } else if thread?.hostDeviceID == nil || thread?.workspacePath != nil {
                        addContextMenu
                    }
                    Spacer(minLength: 4)
                    if host?.isLocal != false { modelControls }
                    Button(action: submitOrStop) {
                        let isStop = thread?.isRunning == true && trimmedPrompt.isEmpty && chosen.isEmpty && showsStop
                        let actionSymbol = isStop ? "stop.fill" : (highlightedHybridRow?.submitSymbol ?? "arrow.up")
                        let actionLabel =
                            isStop ? "Stop" : (highlightedHybridRow?.submitAccessibilityLabel ?? "Send")
                        Image(systemName: actionSymbol)
                            .accessibilityLabel(actionLabel)
                            .font(.system(size: isStop ? 9 : 11.5, weight: .semibold))
                            .foregroundStyle(
                                isStop || canSend ? (colorScheme == .dark ? Color.black : Color.white) : .secondary
                            )
                            .frame(width: 26, height: 26)
                            .background(
                                isStop || canSend
                                    ? (colorScheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.86))
                                    : Color.primary.opacity(0.07),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        !(canSend
                            || (thread?.isRunning == true && trimmedPrompt.isEmpty && chosen.isEmpty && showsStop)))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(minWidth: 0, maxWidth: Self.readingWidth)
            .background(
                colorScheme == .dark
                    ? Color.white.opacity(0.055)
                    : Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: isUniversalNewTab ? 18 : 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: isUniversalNewTab ? 18 : 16, style: .continuous)
                    .strokeBorder(
                        isDropTargeted
                            ? Color.accentColor.opacity(0.75)
                            : isComposerFocused
                                ? OrbitTokens.windowSpecularRim(for: colorScheme)
                                : OrbitTokens.hairlineDivider(for: colorScheme),
                        lineWidth: isDropTargeted ? 1.5 : 0.5
                    )
                    .allowsHitTesting(false)
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted, perform: handleDrop)
            .shadow(
                color: OrbitTokens.webCardShadow(for: colorScheme),
                radius: isUniversalNewTab ? 14 : 8,
                x: 0,
                y: isUniversalNewTab ? 4 : 2
            )
            .background {
                if isComposerFocused && thread?.hostDeviceID == nil {
                    Button("Paste", action: paste)
                        .keyboardShortcut("v", modifiers: .command)
                        .hidden()
                }
                if thread?.isRunning == true {
                    Button("Stop") {
                        if let thread, let turn = thread.runningTurn {
                            ask.stop(thread.id, turn: turn.id)
                        }
                    }
                    .keyboardShortcut(".", modifiers: .command)
                    .hidden()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(minWidth: 0, maxWidth: .infinity)
    }

    private func submitOrStop() {
        if thread?.isRunning == true, trimmedPrompt.isEmpty, chosen.isEmpty {
            if let thread, let turn = thread.runningTurn {
                ask.stop(thread.id, turn: turn.id)
            }
            return
        }
        if let row = highlightedHybridRow {
            executeHybridRow(row)
            return
        }
        submitAsk()
    }

    private func submitAsk() {
        guard
            (!trimmedPrompt.isEmpty || !chosen.isEmpty || !attachments.isEmpty) && !reading
                && ask.sendBlocker(in: thread) == nil
        else { return }
        let pendingID = thread?.id
        let files = attachments
        let active = ensureActiveThread()
        let suggested =
            chosen.isEmpty
            ? String(localized: "What’s in the attached files?")
            : chosen.count == 1
                ? String(localized: "What matters on this page?")
                : String(localized: "Compare these tabs. What matters most?")
        let prompt = trimmedPrompt.isEmpty ? suggested : trimmedPrompt
        let picks = chosen
        let last = active.turns.last?.id
        let draft = trimmedPrompt
        let page = ask.attachedPage(for: active.id)
        guard !picks.isEmpty else {
            ask.send(prompt, in: active.id, page: page, attachments: files)
            ask.setDraft("", for: active.id)
            ask.setAttachments([], for: pendingID)
            return
        }
        reading = true
        Task { @MainActor in
            defer { reading = false }
            guard active.hostDeviceID == nil, let sources = await model?.readSources(picks), thread?.id == active.id,
                thread?.hostDeviceID == nil, thread?.turns.last?.id == last, draft == trimmedPrompt,
                chosen == picks
            else {
                sourceError = true
                return
            }
            let quote = page ?? active.turns.last?.attachedPage
            var context =
                quote.flatMap { $0.selection != nil ? $0 : nil } ?? BrowserAskPageContext(link: nil, title: "")
            context.sources = sources
            ask.send(prompt, in: active.id, page: context, attachments: files)
            ask.setDraft("", for: active.id)
            ask.setAttachments([], for: pendingID)
            chosen = []
            sourceError = false
        }
    }
}

// MARK: - Ask Turn Components

struct OrbitAskTurnView: View {
    let turn: BrowserAskTurn
    var isRemoteHost: Bool = false
    var isCompact: Bool = false
    var bodyFontSize: CGFloat = 14
    let answer: (UUID, Bool, String?) -> Void
    var takeOver: (() -> Void)? = nil
    var retry: (() -> Void)? = nil
    var retryBlocker: String? = nil
    /// Allows an approval and trusts its site from then on.
    var allowAlways: ((UUID) -> Void)? = nil

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @State private var copied = false

    private func receipt(_ title: String, _ text: String, _ address: String?, _ id: UUID?) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: text).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let address { Text(verbatim: address).lineLimit(2).textSelection(.enabled) }
                if let id, let model, model.askSource(id)?.address == address {
                    Button("Show in tab", systemImage: "arrow.up.forward") {
                        guard model.askSource(id)?.address == address else { return }
                        model.browser.selectTab(id)
                        model.pages.select()
                        model.chrome.dismissCommandPalette()
                        model.askPage(id)?.find(String(text.prefix(120)))
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(title.isEmpty ? "Selected passage" : title, systemImage: "text.quote").lineLimit(1)
        }.font(.caption).foregroundStyle(.secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            userMessageBlock

            // Chronological execution order: live thinking & tool-call timeline runs before the assistant's reply prose.
            if turn.state.isRunning || !turn.steps.isEmpty || !turn.reasoning.isEmpty {
                OrbitAskStepsDisclosure(turn: turn)
            }

            if !turn.actionReceipts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turn.actionReceipts) { receipt in
                        OrbitAskReceiptRow(receipt: receipt, showsOpenInFinder: !isRemoteHost)
                    }
                }
            }

            if !turn.reply.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    OrbitAskMarkdownView(
                        text: turn.reply,
                        bodyFont: .system(size: bodyFontSize),
                        mathFontSize: bodyFontSize + 0.5
                    )
                    .lineSpacing(4)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                    if turn.state == .done {
                        HStack(spacing: 10) {
                            copyButton
                            if let retry, retryBlocker == nil {
                                retryInlineButton(action: retry)
                            }
                            Text(
                                verbatim: (turn.finishedAt ?? turn.startedAt).formatted(
                                    date: .omitted, time: .shortened)
                            )
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                        }
                        .padding(.top, 2)
                        .opacity(isHovering || copied ? 1 : 0.001)
                        .animation(.easeOut(duration: 0.14), value: isHovering)
                    }
                }
            }

            if let approval = turn.approval {
                OrbitAskApprovalView(
                    approval: approval,
                    isRemoteHost: isRemoteHost,
                    answer: { allowed, chosenPath in
                        answer(approval.id, allowed, chosenPath)
                    },
                    takeOver: approval.kind == .action ? takeOver : nil,
                    allowAlways: approval.kind == .action && approval.isUndoable && !approval.site.isEmpty
                        ? allowAlways.map { allow in { allow(approval.id) } } : nil
                )
            }

            statusAndFootnotes
        }
        .onHover { isHovering = $0 }
    }

    /// Clean, softly tinted right-aligned user message bubble (keeps user intent visually distinct from assistant prose).
    private var userMessageBlock: some View {
        VStack(alignment: .trailing, spacing: 5) {
            if let page = turn.attachedPage {
                userAttachedContextPill(page)
            }
            if !turn.attachments.isEmpty {
                Label(turn.attachments.map(\.filename).joined(separator: ", "), systemImage: "paperclip")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background {
                        Capsule().fill(Color.primary.opacity(0.05))
                    }
            }

            HStack(spacing: 0) {
                Spacer(minLength: isCompact ? 16 : 64)
                Text(verbatim: displayPrompt)
                    .font(.system(size: bodyFontSize, weight: .regular))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9.5)
                    .background {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.095 : 0.055))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), lineWidth: 0.5)
                    }
                    .frame(maxWidth: isCompact ? .infinity : 540, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder
    private func userAttachedContextPill(_ page: BrowserAskPageContext) -> some View {
        let sources = page.sources ?? []
        if sources.isEmpty {
            if let quote = page.selection {
                receipt(page.displayTitle, quote, page.address, page.tabID)
            } else if !page.displayTitle.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "globe")
                        .font(.system(size: 10))
                    Text(verbatim: page.displayTitle)
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background {
                    Capsule().fill(Color.primary.opacity(0.05))
                }
                .frame(maxWidth: isCompact ? 260 : 380, alignment: .trailing)
            }
        } else {
            let extra = page.selection != nil && !sources.contains(where: { $0.id == page.tabID })
            let count = sources.count + (extra ? 1 : 0)
            DisclosureGroup(count == 1 ? "1 source" : "\(count) sources") {
                if let quote = page.selection { receipt("Selection", quote, page.address, page.tabID) }
                ForEach(sources) { source in
                    receipt(source.title, source.excerpt, source.address, source.id)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    /// Copies the finished reply, as Markdown, and shows a checkmark briefly.
    private var copyButton: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(turn.reply, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5))
                if copied {
                    Text("Copied")
                        .font(.system(size: 11))
                }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copied ? "Copied" : "Copy")
        .help("Copy response")
    }

    private func retryInlineButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.uturn.left")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Retry")
        .help("Retry turn")
    }

    private var displayPrompt: String {
        if let range = turn.prompt.range(of: "\n\n<!--orbit-context-->") {
            return String(turn.prompt[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return turn.prompt
    }

    @ViewBuilder
    private var statusAndFootnotes: some View {
        switch turn.state {
        case .running:
            EmptyView()
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red.opacity(0.85))
                    Text(verbatim: message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
                if let retry {
                    Button("Retry", action: retry)
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                        .disabled(retryBlocker != nil)
                }
            }
        case .stopped, .redirected:
            Text(verbatim: turn.state.title)
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
        case .done:
            EmptyView()
        }

        if !turn.memoryReceipts.isEmpty {
            OrbitAskMemoryFootnote(turn: turn)
        }
    }
}

/// T3 Code-matching live thinking stream and collapsed-when-done tool activity group.
struct OrbitAskStepsDisclosure: View {
    let turn: BrowserAskTurn

    @State private var expanded = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasDetails: Bool { !turn.steps.isEmpty || !turn.reasoning.isEmpty }
    private var hasActiveStep: Bool { turn.steps.contains { !$0.isFinished } }
    private var showsThinkingPlaceholder: Bool {
        turn.state.isRunning && turn.reply.isEmpty && turn.approval == nil && !hasActiveStep
    }

    private static func durationLabel(from start: Date, to end: Date) -> String {
        let total = max(1, Int(end.timeIntervalSince(start).rounded()))
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
        return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
    }

    private func finishedHeaderLabel() -> String {
        if turn.state.endedEarly {
            if let end = turn.finishedAt {
                return "You stopped after \(Self.durationLabel(from: turn.startedAt, to: end))"
            }
            return "You stopped"
        }
        if let end = turn.finishedAt {
            return "Worked for \(Self.durationLabel(from: turn.startedAt, to: end))"
        }
        let count = turn.steps.count
        if count == 0 { return "Thought" }
        return count == 1 ? "1 step" : "\(count) steps"
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: turn.state.isRunning ? 1 : 3600)) { context in
            if turn.state.isRunning {
                liveBody(now: context.date)
            } else {
                finishedBody
            }
        }
    }

    private func liveBody(now: Date) -> some View {
        let elapsed = Self.durationLabel(from: turn.startedAt, to: now)
        let thought = OrbitAskWorkSummary.liveThoughtLine(from: turn.reasoning)
        let completedSteps = turn.steps.filter(\.isFinished)
        let activeStep = turn.steps.last(where: { !$0.isFinished })
        let completedSummary = OrbitAskWorkSummary.describe(steps: completedSteps)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(verbatim: "Working for \(elapsed)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.vertical, 2)

            if hasDetails {
                Rectangle()
                    .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                    .frame(height: 0.5)
            }

            if let completedSummary {
                Button {
                    let animation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.16)
                    withAnimation(animation) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: completedSummary.symbol)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, alignment: .center)
                        Text(verbatim: completedSummary.text)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expanded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(completedSteps) { step in
                            stepRow(step)
                        }
                    }
                    .padding(.leading, 18)
                }
            }

            if !thought.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "brain")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 19, alignment: .center)
                    Text(verbatim: thought)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }

            if let activeStep {
                stepRow(activeStep)
            } else if showsThinkingPlaceholder {
                OrbitAskThinkingPulseRow(reduceMotion: reduceMotion)
            }

            Rectangle()
                .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                .frame(height: 0.5)
                .padding(.top, 2)
        }
    }

    private var finishedBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                guard hasDetails else { return }
                let animation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.16)
                withAnimation(animation) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: finishedHeaderLabel())
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    if hasDetails {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 8)
                    Text(
                        verbatim: (turn.finishedAt ?? turn.startedAt).formatted(
                            date: .omitted, time: .shortened)
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded, hasDetails {
                VStack(alignment: .leading, spacing: 8) {
                    if let workSummary = OrbitAskWorkSummary.describe(steps: turn.steps) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: workSummary.symbol)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, alignment: .center)
                                Text(verbatim: workSummary.text)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(turn.steps) { step in
                                    stepRow(step)
                                }
                            }
                            .padding(.leading, 18)
                        }
                    }

                    if !turn.reasoning.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "brain")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 18, alignment: .center)
                            ScrollView(showsIndicators: false) {
                                Text(verbatim: turn.reasoning)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 240)
                        }
                    }
                }
                .padding(.bottom, 4)
            }

            Rectangle()
                .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                .frame(height: 0.5)
        }
    }

    private func stepRow(_ step: BrowserAskStep) -> some View {
        let detail = OrbitAskWorkSummary.scrubbedDetail(for: step)
        let isActive = !step.isFinished && !step.isError
        let label =
            isActive
            ? OrbitAskWorkSummary.activeActionLabel(for: step.toolName)
            : OrbitAskWorkSummary.actionLabel(for: step.toolName)
        return HStack(spacing: 6) {
            Image(systemName: OrbitAskWorkSummary.symbol(for: step.toolName))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .center)
            if isActive {
                OrbitActivityShimmer(active: true, reduceMotion: reduceMotion) {
                    HStack(spacing: 5) {
                        Text(verbatim: label)
                            .font(.system(size: 13, weight: .regular))
                            .lineLimit(1)
                        if let detail {
                            Text(verbatim: detail)
                                .font(.system(size: 13, design: detail.hasPrefix("/") ? .monospaced : .default))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            } else {
                Text(verbatim: label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.86))
                    .lineLimit(1)
                if let detail {
                    Text(verbatim: detail)
                        .font(.system(size: 12, design: detail.hasPrefix("/") ? .monospaced : .default))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if detail.hasPrefix("/") {
                        Button {
                            if FileManager.default.fileExists(atPath: detail) {
                                NSWorkspace.shared.activateFileViewerSelecting([
                                    URL(fileURLWithPath: detail)
                                ])
                            }
                        } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Reveal file in Finder")
                    }
                }
            }
            Spacer(minLength: 4)
            stepStatusGlyph(step)
                .frame(width: 14, height: 14)
        }
        .frame(minHeight: 22)
    }

    @ViewBuilder
    private func stepStatusGlyph(_ step: BrowserAskStep) -> some View {
        if step.isError {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.red.opacity(0.8))
        } else if step.isFinished {
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
        } else {
            EmptyView()
        }
    }
}

/// Inline approval in the Ask transcript, drawn by the shared `OrbitApprovalCard` so it matches the
/// "Needs you" popover and the Agents card (plus workspace folder picker via `NSOpenPanel`).
struct OrbitAskApprovalView: View {
    let approval: BrowserAskApproval
    var isRemoteHost: Bool = false
    let answer: (_ allowed: Bool, _ chosenWorkspacePath: String?) -> Void
    var takeOver: (() -> Void)? = nil
    var allowAlways: (() -> Void)? = nil

    @State private var showsDetail = false
    @State private var showsRemotePathEntry = false
    @State private var remoteFolderPath = ""

    private var primaryTitle: String? {
        switch approval.kind {
        case .workspaceWrite:
            return String(localized: "Use folder")
        case .workspaceMissing:
            return String(localized: "Choose folder…")
        case .action:
            // Older hosts send no verb; keep their "Send…" summaries reading as Send.
            let legacySend =
                approval.fieldDiffs.isEmpty && approval.actionVerb == nil
                && approval.summary.lowercased().hasPrefix("send")
            return legacySend ? String(localized: "Send") : nil
        }
    }

    private var subtitle: String? {
        if let candidate = approval.candidatePath, !candidate.isEmpty {
            return AskSessionStore.abbreviateHome(candidate)
        }
        if !approval.site.isEmpty { return "\(approval.toolName) · \(approval.site)" }
        return approval.toolName.isEmpty ? nil : approval.toolName
    }

    private var showsRemoteEntry: Bool {
        showsRemotePathEntry || (isRemoteHost && approval.kind == .workspaceMissing)
    }

    private var secondaryActions: [OrbitApprovalSecondaryAction] {
        switch approval.kind {
        case .workspaceWrite:
            let other = String(localized: "Other…")
            if isRemoteHost {
                return [
                    OrbitApprovalSecondaryAction(title: other) {
                        remoteFolderPath = approval.candidatePath ?? ""
                        showsRemotePathEntry = true
                    }
                ]
            }
            return [OrbitApprovalSecondaryAction(title: other, action: pickFolderAndAllow)]
        case .workspaceMissing:
            return []
        case .action:
            var actions: [OrbitApprovalSecondaryAction] = []
            if approval.detail != nil {
                actions.append(
                    OrbitApprovalSecondaryAction(
                        title: showsDetail ? String(localized: "Hide") : String(localized: "Details")
                    ) { showsDetail.toggle() })
            }
            if let takeOver {
                actions.append(OrbitApprovalSecondaryAction(title: String(localized: "Take Over"), action: takeOver))
            }
            if let allowAlways {
                actions.append(
                    OrbitApprovalSecondaryAction(
                        title: String(localized: "Always Allow on \(approval.site)"), action: allowAlways))
            }
            return actions
        }
    }

    var body: some View {
        OrbitApprovalCard(
            approval: approval,
            subtitle: subtitle,
            primaryTitle: primaryTitle,
            showsPrimary: !(approval.kind == .workspaceMissing && isRemoteHost),
            accessibilityPrefix: "orbit-ask-approval",
            secondaryActions: secondaryActions,
            onPrimary: primaryAction,
            onSkip: { answer(false, nil) },
            accessory: { approvalAccessory }
        )
    }

    @ViewBuilder
    private var approvalAccessory: some View {
        if showsDetail, let detail = approval.detail, !detail.isEmpty {
            Text(verbatim: detail)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }

        if showsRemoteEntry {
            HStack(spacing: 6) {
                TextField("/Users/you/Projects/app", text: $remoteFolderPath)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .onSubmit(submitRemoteFolder)
                Button("Allow", action: submitRemoteFolder)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .disabled(!remoteFolderPath.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"))
            }
        }
    }

    private func primaryAction() {
        switch approval.kind {
        case .workspaceWrite: answer(true, approval.candidatePath)
        case .workspaceMissing: pickFolderAndAllow()
        case .action: answer(true, nil)
        }
    }

    private func pickFolderAndAllow() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Project Folder"
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let candidate = approval.candidatePath {
            panel.directoryURL = URL(fileURLWithPath: candidate, isDirectory: true).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        answer(true, url.path)
    }

    private func submitRemoteFolder() {
        let path = remoteFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/") else { return }
        answer(true, path)
    }
}

/// One-line receipt for resolved approvals or workspace bindings.
private struct OrbitAskReceiptRow: View {
    let receipt: BrowserAskActionReceipt
    let showsOpenInFinder: Bool

    private var symbol: String {
        switch receipt.outcome {
        case .allowed: "checkmark"
        case .skipped: "minus"
        case .createdWorkspace: "folder.badge.plus"
        case .boundWorkspace: "folder"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(verbatim: receipt.summary)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail = receipt.detail, !detail.isEmpty {
                Text(verbatim: "· \(detail)")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            if showsOpenInFinder, let folderPath = receipt.folderPath {
                Button("Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([
                        URL(fileURLWithPath: folderPath, isDirectory: true)
                    ])
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Quiet `Memory` footnote shown ONLY when a turn actually received notes from memory.
struct OrbitAskMemoryFootnote: View {
    let turn: BrowserAskTurn

    @State private var isPresented = false
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?

    private var label: String {
        let count = turn.memoryReceipts.count
        return count == 1 ? "Memory · 1 note" : "Memory · \(count) notes"
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Text(verbatim: label)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(turn.memoryReceipts) { receipt in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: receipt.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(verbatim: "\(receipt.scopeLabel) · \(receipt.matchReason)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            if let excerpt = receipt.excerpt, !excerpt.isEmpty {
                                Text(verbatim: excerpt)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.primary.opacity(0.82))
                                    .lineLimit(4)
                                    .textSelection(.enabled)
                                HStack(spacing: 8) {
                                    Button("Reveal in Finder") {
                                        let url = MemoryVault.defaultRootDirectory.appending(path: receipt.filePath)
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)

                                    if turn.remoteMessageID == nil, let spaceID = turn.spaceID {
                                        Button("Forget") {
                                            Task {
                                                guard let memory = ohm?.activate().memory else { return }
                                                memory.access = BrowserMemoryAccess(spaceID: spaceID, isPrivate: false)
                                                await memory.forget(blockID: receipt.id)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.red.opacity(0.8))
                                    }
                                }
                                .padding(.top, 2)
                            } else {
                                Text(receipt.excerpt == nil ? "Stored on paired Mac" : "Forgotten")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if receipt.id != turn.memoryReceipts.last?.id {
                            Divider()
                        }
                    }
                }
                .padding(14)
            }
            .frame(width: 280)
            .frame(maxHeight: 280)
        }
    }
}

/// Quiet host switcher rendered ONLY when at least one linked Mac is online via Device Link.
struct OrbitAskHostMenu: View {
    let ask: AskSessionStore
    let selectedHostID: UUID?
    var isDisabled: Bool = false
    let onSelect: (UUID?) -> Void

    private var selectedHost: BrowserAskHost? {
        ask.hosts.first { $0.id == selectedHostID } ?? ask.hosts.first
    }

    var body: some View {
        Menu {
            ForEach(ask.hosts) { candidate in
                Button {
                    onSelect(candidate.id)
                } label: {
                    Label(
                        candidate.isLocal
                            ? candidate.name : "\(candidate.name)\(candidate.isReachable ? "" : " (Offline)")",
                        systemImage: candidate.id == selectedHost?.id ? "checkmark" : candidate.symbol
                    )
                }
                .disabled(!candidate.isReachable && candidate.id != selectedHost?.id)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selectedHost?.symbol ?? "desktopcomputer")
                    .font(.system(size: 10.5))
                Text(verbatim: selectedHost?.name ?? "This Mac")
                    .font(.system(size: 11.5))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isDisabled)
    }
}

// MARK: - T3-Style Working / Settled Thread Sidebar

/// Native T3 Code-inspired thread triage sidebar with Pinned, Active, collapsible
/// Working and Settled shelves, customizable thread row cards, hover quick-settle,
/// and subtle undo toast.
private struct OrbitAskThreadSidebar: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedThreadID: UUID?
    let recentlySettledID: UUID?
    let onSelect: (UUID) -> Void
    let onSettle: (UUID) -> Void
    let onUndoSettle: () -> Void
    let onNewThread: (_ hostDeviceID: UUID?, _ workspacePath: String?) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var layoutStore = AskSidebarRowLayoutStore.shared
    @State private var searchText = ""
    @State private var showsSearch = false
    @State private var showsLayoutSheet = false
    @State private var renamingThreadID: UUID?
    @State private var renameDraft = ""
    @AppStorage("orbit.ask.workingShelfExpanded") private var workingExpanded = true
    @AppStorage("orbit.ask.settledShelfExpanded") private var settledExpanded = false

    private var layout: AskSidebarRowLayout { layoutStore.layout }
    private var showHost: Bool { ask.hosts.count > 1 }
    private var buckets: AskSessionStore.TriageBuckets {
        ask.triageBuckets(workingShelfEnabled: layout.workingShelfEnabled, query: searchText)
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            sidebarHeader

            Rectangle()
                .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                .frame(height: 0.5)

            if showsSearch {
                searchBar
            }

            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) {
                            topSections
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: .infinity)

                    if showsBottomShelves {
                        Rectangle()
                            .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                            .frame(height: 0.5)

                        bottomShelves
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                    }
                }

                if recentlySettledID != nil {
                    undoPill
                        .padding(.horizontal, 8)
                        .padding(.bottom, showsBottomShelves ? 44 : 8)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
        }
        .background {
            Color.primary.opacity(colorScheme == .dark ? 0.03 : 0.022)
        }
        .sheet(isPresented: $showsLayoutSheet) {
            OrbitSidebarRowLayoutSheet(store: layoutStore)
        }
    }

    // MARK: - Header & Search

    private var sidebarHeader: some View {
        HStack(spacing: 6) {
            Text("Threads")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)

            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    showsSearch.toggle()
                    if !showsSearch { searchText = "" }
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(showsSearch ? .primary : .secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Filter threads")

            Button {
                showsLayoutSheet = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Customize sidebar rows")

            if ask.hosts.count > 1 {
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
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New Thread")
            } else {
                Button {
                    onNewThread(nil, nil)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("New Thread")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: OrbitTokens.topbarHeight)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            TextField("Filter threads…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    // MARK: - Top Sections (Pinned + Active)

    @ViewBuilder
    private var topSections: some View {
        if !buckets.pinned.isEmpty {
            sectionMicroLabel("Pinned")
            ForEach(buckets.pinned) { item in
                threadRow(item)
            }
            if !buckets.active.isEmpty {
                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 0.5)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
        }

        if !buckets.active.isEmpty {
            ForEach(buckets.active) { item in
                threadRow(item)
            }
        } else if buckets.pinned.isEmpty && buckets.working.isEmpty {
            VStack(spacing: 4) {
                Text(
                    !searchText.isEmpty
                        ? "No matching threads"
                        : (buckets.settled.isEmpty ? "No threads yet" : "All settled")
                )
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 28)
        }
    }

    // MARK: - Pinned Bottom Shelves (Working + Settled)

    private var showsWorkingShelf: Bool {
        layout.workingShelfEnabled && !buckets.working.isEmpty
    }

    private var showsBottomShelves: Bool {
        showsWorkingShelf || !buckets.settled.isEmpty
    }

    @ViewBuilder
    private var bottomShelves: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsWorkingShelf {
                OrbitAskShelfRowButton(
                    title: String(localized: "Working"),
                    count: buckets.working.count,
                    isExpanded: workingExpanded,
                    showsLiveSpinner: true
                ) {
                    withAnimation(.easeOut(duration: 0.16)) { workingExpanded.toggle() }
                }

                if workingExpanded {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(buckets.working) { item in
                                threadRow(item)
                            }
                        }
                    }
                    .frame(maxHeight: 168)
                }
            }

            if !buckets.settled.isEmpty {
                let showSettledRows = settledExpanded || !searchText.isEmpty
                OrbitAskShelfRowButton(
                    title: String(localized: "Settled"),
                    count: buckets.settled.count,
                    isExpanded: showSettledRows,
                    showsLiveSpinner: false
                ) {
                    withAnimation(.easeOut(duration: 0.16)) { settledExpanded.toggle() }
                }

                if showSettledRows {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(buckets.settled) { item in
                                threadRow(item)
                            }
                        }
                    }
                    .frame(maxHeight: 224)
                }
            }
        }
    }

    private func sectionMicroLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 9)
            .padding(.top, 2)
            .padding(.bottom, 2)
    }

    // MARK: - Row & Undo Pill

    @ViewBuilder
    private func threadRow(_ item: BrowserAskThread) -> some View {
        if renamingThreadID == item.id {
            HStack(spacing: 6) {
                TextField("Thread title", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onSubmit {
                        ask.renameThread(item.id, to: renameDraft)
                        renamingThreadID = nil
                    }
                    .onExitCommand { renamingThreadID = nil }
                Button("Save") {
                    ask.renameThread(item.id, to: renameDraft)
                    renamingThreadID = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            }
        } else {
            OrbitAskSidebarThreadCard(
                snapshot: OrbitAskSidebarRowSnapshot.from(thread: item, ask: ask),
                layout: layout,
                showHost: showHost,
                isSelected: item.id == selectedThreadID,
                canQuickSettle: item.canSettle || item.isSettled,
                onSelect: { onSelect(item.id) },
                onQuickToggleSettle: {
                    if item.isSettled {
                        ask.unsettleThread(item.id)
                    } else {
                        onSettle(item.id)
                    }
                }
            )
            .contextMenu {
                if item.canSettle || item.isSettled {
                    Button {
                        if item.isSettled {
                            ask.unsettleThread(item.id)
                        } else {
                            onSettle(item.id)
                        }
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
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    ask.deleteThread(item.id)
                } label: {
                    Label("Delete Thread", systemImage: "trash")
                }
            }
        }
    }

    private var undoPill: some View {
        HStack(spacing: 8) {
            Text("Settled thread")
                .font(.system(size: 11.5))
                .foregroundStyle(.primary.opacity(0.88))
            Spacer(minLength: 4)
            Button("Undo", action: onUndoSettle)
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(colorScheme == .dark ? Color(white: 0.16) : Color.white)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        }
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.08), radius: 8, y: 2)
    }
}

/// T3-style collapsible shelf row (`Settled        144 >` / `Working   ◌ 2 >`)
/// anchored cleanly at the bottom of the sidebar with trailing count and disclosure chevron.
private struct OrbitAskShelfRowButton: View {
    let title: String
    let count: Int
    let isExpanded: Bool
    let showsLiveSpinner: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if showsLiveSpinner {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.52)
                        .frame(width: 10, height: 10)
                }
                Text(verbatim: title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text("\(count)")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isHovered
                            ? Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.045)
                            : Color.clear
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

/// Interactive thread card with quiet hover background and 1-click hover Settle / Un-settle button.
private struct OrbitAskSidebarThreadCard: View {
    let snapshot: OrbitAskSidebarRowSnapshot
    let layout: AskSidebarRowLayout
    let showHost: Bool
    let isSelected: Bool
    let canQuickSettle: Bool
    let onSelect: () -> Void
    let onQuickToggleSettle: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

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
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(cardFill)
                }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)

            if isHovered && canQuickSettle {
                Button(action: onQuickToggleSettle) {
                    Image(systemName: snapshot.isSettled ? "arrow.uturn.backward.circle" : "checkmark.circle")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        }
                }
                .buttonStyle(.plain)
                .padding(.trailing, 5)
                .help(snapshot.isSettled ? "Unsettle thread" : "Settle thread")
                .transition(.opacity)
            }
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }

    private var cardFill: Color {
        if isSelected {
            return OrbitTokens.activeTabFill(for: colorScheme)
        }
        if isHovered {
            return OrbitTokens.hoverFill(for: colorScheme)
        }
        return Color.clear
    }
}

// MARK: - Hybrid New Tab Omnibox Routing

enum OrbitNewTabOmniboxRouter {
    private static let askLeadWords: Set<String> = [
        "what", "whats", "what's", "why", "how", "who", "when", "where", "which",
        "can", "could", "would", "should", "is", "are", "do", "does", "did",
        "explain", "summarize", "compare", "write", "draft", "make", "create",
        "build", "chart", "plot", "graph", "help", "find", "show", "tell",
        "give", "list", "analyze", "debug", "fix", "check", "translate", "rewrite",
    ]

    static func looksLikeAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://")
            || lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/")
            || lower.hasPrefix("127.0.0.1")
        {
            return true
        }
        guard trimmed.contains("."), !trimmed.hasPrefix("."), !trimmed.hasSuffix("."), !trimmed.contains("..") else {
            return false
        }
        let hostAndPort = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init) ?? trimmed
        let host = hostAndPort.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostAndPort
        let tld = host.split(separator: ".").last.map(String.init) ?? ""
        return tld.count >= 2 && tld.allSatisfy(\.isLetter)
    }

    static func prefersAskByDefault(
        prompt: String,
        topKind: PaletteRowKind?,
        hasAskContext: Bool,
        override: Bool?
    ) -> Bool {
        if hasAskContext { return true }
        if let override { return override }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if looksLikeAddress(trimmed) { return false }
        if topKind == .calculation { return false }
        if trimmed.contains("?") { return true }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        if words.count >= 4 { return true }
        if words.count >= 2, let first = words.first {
            let lead = String(first).lowercased().trimmingCharacters(in: .punctuationCharacters)
            if askLeadWords.contains(lead) { return true }
        }
        if let topKind {
            switch topKind {
            case .openAddress, .tab, .pinnedTab, .savedTab, .space:
                return false
            case .history where !trimmed.contains(where: \.isWhitespace):
                return false
            default:
                break
            }
        }
        return false
    }
}
