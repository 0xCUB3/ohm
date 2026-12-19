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
    var onCloseDrawer: (() -> Void)? = nil
    var onClearDone: (() -> Void)? = nil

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
                    onCloseDrawer: onCloseDrawer,
                    onClearDone: onClearDone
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
            }
        }
        .background { if onCloseDrawer == nil { Color(nsColor: .textBackgroundColor) } }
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
    static let readingWidth = OrbitTokens.readingWidth

    let ask: AskSessionStore
    let boundThreadID: Binding<UUID?>?
    let isDrawerPresented: Bool
    let externalSourcePickerPresented: Binding<Bool>?
    let onOpenSettings: ((BrowserSettingsDestination?) -> Void)?
    let onExpandToFullTab: (() -> Void)?
    let onCloseDrawer: (() -> Void)?
    let onClearDone: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isComposerFocused: Bool
    @State private var showsStop = false
    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @State private var chosen: [AskSource] = []
    @State private var reading = false
    @State private var sourceError = false
    @State private var changedSources: [String] = []
    @State private var localShowsSourcePicker = false
    @SceneStorage("orbitAskShowsThreadSidebar") private var showsThreadSidebar = true
    @State private var isDropTargeted = false

    private var isDrawer: Bool { onCloseDrawer != nil }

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

    private var sourceMenu: some View {
        Button {
            showsSourcePicker.toggle()
        } label: {
            Image(systemName: "rectangle.on.rectangle")
                .foregroundStyle(chosen.isEmpty ? Color.secondary : Color.accentColor)
                .frame(width: 22, height: 24)
        }
        .buttonStyle(.borderless)
        .disabled(reading)
        .accessibilityLabel("Tabs")
        .help("Choose up to six open pages to compare")
    }

    @ViewBuilder
    private var workspaceButton: some View {
        let isLocal = thread?.hostDeviceID == nil
        let currentName = thread?.workspaceName
        if isLocal || thread?.workspacePath != nil {
            Menu {
                if isLocal {
                    Button {
                        chooseWorkspaceFolder()
                    } label: {
                        Label("Choose Folder…", systemImage: "folder.badge.plus")
                    }
                }
                if let path = thread?.workspacePath {
                    if isLocal {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([
                                URL(fileURLWithPath: path, isDirectory: true)
                            ])
                        } label: {
                            Label("Reveal in Finder", systemImage: "arrow.up.forward.square")
                        }
                    }
                    Button(role: .destructive) {
                        if let id = thread?.id { ask.setWorkspace(nil, for: id) }
                    } label: {
                        Label("Clear Folder", systemImage: "xmark.circle")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: currentName == nil ? "folder" : "folder.fill")
                        .font(.system(size: 10.5))
                    if !isDrawer || currentName != nil {
                        Text(verbatim: currentName ?? String(localized: "Folder"))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: isDrawer ? 82 : 120)
                    }
                }
                .foregroundStyle(currentName == nil ? Color.secondary : Color.primary)
                .padding(.horizontal, isDrawer && currentName == nil ? 6 : 7)
                .frame(height: 22)
                .background(Color.primary.opacity(currentName == nil ? 0.04 : 0.08), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .disabled(thread?.isRunning == true)
            .help(currentName.map { "Workspace: \($0)" } ?? "Bind a workspace folder to this thread")
        }
    }

    @ViewBuilder
    private var activeTabContextControl: some View {
        if thread?.hostDeviceID == nil {
            let attached = ask.attachedPage(for: thread?.id)
            if let activePage = currentWebPageContext {
                Button {
                    ask.setAttachedPage(attached == nil ? activePage : nil, for: thread?.id)
                } label: {
                    HStack(spacing: 4) {
                        Text("@tab")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        if !isDrawer {
                            Text(verbatim: (attached ?? activePage).displayTitle)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 130)
                        }
                    }
                    .foregroundStyle(attached != nil ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(
                        attached != nil ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .help(attached != nil ? "Detach tab context" : "Attach \(activePage.displayTitle) (@tab)")
            } else if !openAttachablePages.isEmpty {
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
                    HStack(spacing: 4) {
                        Text("@tab")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        if let attached, !isDrawer {
                            Text(verbatim: attached.displayTitle)
                                .font(.system(size: 11.5))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 130)
                        }
                    }
                    .foregroundStyle(attached != nil ? Color.accentColor : Color.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(
                        attached != nil ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05),
                        in: Capsule()
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("Attach an open tab as context (@tab)")
            }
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

    private var attachButton: some View {
        Button(action: chooseAttachments) {
            Image(systemName: "paperclip")
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 24)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Attach Files")
        .help("Attach images, PDFs or other files")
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
                    Label("Edit compared tabs", systemImage: "pencil")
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
                    Label("Refresh comparison", systemImage: "arrow.clockwise")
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
                    Label("Clear tabs", systemImage: "xmark")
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
        } else {
            ask.selectedThreadID = id
        }
    }

    private func ensureActiveThread() -> BrowserAskThread {
        if let thread { return thread }
        let created = ask.startThread(select: boundThreadID == nil)
        if let boundThreadID {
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

    private var canSend: Bool {
        (!trimmedPrompt.isEmpty || !chosen.isEmpty || !attachments.isEmpty) && !reading
            && ask.sendBlocker(in: thread) == nil
    }

    var body: some View {
        GeometryReader { proxy in
            let canShowSidebar = onCloseDrawer == nil && proxy.size.width >= 720
            let sidebarVisible = canShowSidebar && showsThreadSidebar
            let sidebarWidth: CGFloat = sidebarVisible ? 236 : 0
            let mainWidth = max(0, proxy.size.width - sidebarWidth)
            let width = min(mainWidth, Self.readingWidth + 2 * OrbitTokens.inset)

            HStack(spacing: 0) {
                if sidebarVisible {
                    OrbitAskThreadSidebar(
                        ask: ask,
                        selectedThreadID: activeThreadID,
                        onSelect: { id in
                            selectThread(id)
                            isComposerFocused = true
                        },
                        onNewThread: { hostID, workspacePath in
                            let created = ask.startThread(
                                on: hostID, workspacePath: workspacePath, select: boundThreadID == nil)
                            selectThread(created.id)
                            isComposerFocused = true
                        }
                    )
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity)
                    Divider()
                }

                VStack(spacing: 0) {
                    header(showsSidebarToggle: canShowSidebar).frame(width: width)
                    ZStack(alignment: .bottomLeading) {
                        transcriptArea(width: width).frame(width: width).frame(maxHeight: .infinity)
                        if showsSourcePicker {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { showsSourcePicker = false }
                            sourcePickerPopover
                                .orbitGlassSurface(
                                    in: RoundedRectangle(cornerRadius: OrbitTokens.peekCornerRadius, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: OrbitTokens.peekCornerRadius, style: .continuous)
                                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                                }
                                .orbitElevatedShadow(colorScheme: colorScheme, prominence: .popover)
                                .padding(.leading, OrbitTokens.inset)
                                .padding(.bottom, 6)
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    composerBar.frame(width: width)
                }
                .frame(width: mainWidth, height: proxy.size.height)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .onExitCommand {
                if showsSourcePicker {
                    showsSourcePicker = false
                }
            }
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

    private func header(showsSidebarToggle: Bool) -> some View {
        let sidebarVisible = showsSidebarToggle && showsThreadSidebar
        return HStack(spacing: 8) {
            if showsSidebarToggle {
                Button("Toggle Threads", systemImage: "sidebar.left") {
                    withAnimation(.easeOut(duration: 0.16)) { showsThreadSidebar.toggle() }
                }
                .fixedSize()
                .help(showsThreadSidebar ? "Hide Threads Sidebar" : "Show Threads Sidebar")
            }
            if !sidebarVisible {
                threadSwitcherMenu
                    .layoutPriority(0)
            } else if let title = thread?.title, !title.isEmpty {
                Text(verbatim: title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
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
                        .background(
                            Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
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
            if let onExpandToFullTab {
                Button("Open as Full Tab", systemImage: "arrow.up.left.and.arrow.down.right", action: onExpandToFullTab)
                    .fixedSize().help("Open as Full Tab").accessibilityIdentifier("orbit-ask-drawer-expand")
            }
            if let onCloseDrawer {
                Button("Close Ask", systemImage: "xmark", action: onCloseDrawer)
                    .fixedSize().help("Close Ask (⇧⌘A)").accessibilityIdentifier("orbit-ask-drawer-close")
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

            let visibleThreads = ask.threads.filter { !$0.isArchived }
            if !visibleThreads.isEmpty {
                Divider()
                ForEach(visibleThreads.prefix(15)) { item in
                    Button {
                        selectThread(item.id)
                    } label: {
                        if item.id == thread?.id {
                            Label(item.title, systemImage: "checkmark")
                        } else {
                            Text(verbatim: item.title)
                        }
                    }
                }
            }

            if let onClearDone {
                Divider()
                Button(action: onClearDone) {
                    Label("Clear Done Agents", systemImage: "checkmark.circle")
                }
            }

            if let thread {
                Divider()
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
                            Text(p.readiness.title)
                        } else if p.id == "pi", p.models.count > 8 {
                            modelChoices(p.models.filter(\.isDefault), provider: p, selected: model?.id)
                            let groups = Dictionary(grouping: p.models.filter { !$0.isDefault }) {
                                String($0.id.prefix { $0 != "/" })
                            }
                            ForEach(groups.keys.sorted(), id: \.self) { group in
                                Menu(group) { modelChoices(groups[group] ?? [], provider: p, selected: model?.id) }
                            }
                        } else {
                            modelChoices(p.models, provider: p, selected: model?.id)
                        }
                    }
                }
                Divider()
                Button("Refresh Agents") { Task { await ask.refreshProviders() } }
                if let onOpenSettings { Button("Ask Settings…") { onOpenSettings(.ask) } }
            } label: {
                Label(label, systemImage: provider?.symbol ?? "cpu")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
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
                    Picker("Reasoning effort", selection: effortSelection) {
                        ForEach(model.efforts) { level in
                            Text(verbatim: level.title).tag(level.id)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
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
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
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
                Label(model.title, systemImage: chosen ? "checkmark" : provider.symbol)
            }
        }
    }

    // MARK: - Transcript

    @ViewBuilder
    private func transcriptArea(width: CGFloat) -> some View {
        if let thread, !thread.turns.isEmpty {
            let opensAtTop = !thread.isRunning && thread.turns.count == 1
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(thread.turns) { turn in
                        OrbitAskTurnView(
                            turn: turn,
                            isRemoteHost: thread.hostDeviceID != nil,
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
                .frame(width: max(0, width - 2 * OrbitTokens.inset), alignment: .leading)
                .padding(OrbitTokens.inset)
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

            if let page = ask.attachedPage(for: thread?.id), isDrawer {
                HStack(spacing: 6) {
                    Text("@tab")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                    Text(verbatim: page.displayTitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        ask.setAttachedPage(nil, for: thread?.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: Self.readingWidth)
            }

            if let turn = thread?.turns.last, let sources = turn.attachedPage?.sources,
                thread?.hostDeviceID == nil, !turn.state.isRunning, chosen.isEmpty
            {
                comparisonStatus(sources, turn: turn).frame(maxWidth: Self.readingWidth)
            }
            if sourceError { Text("A tab changed or is unavailable. Choose tabs again.").font(.caption) }
            if !attachments.isEmpty { attachmentStrip }
            if !chosen.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(chosen) { source in
                            Button {
                                chosen.removeAll { $0.id == source.id }
                                sourceError = false
                            } label: {
                                Label(source.title, systemImage: "xmark.circle").lineLimit(1).frame(maxWidth: 160)
                            }.help("Remove from comparison without closing this tab")
                        }
                    }.font(.caption).buttonStyle(.plain).foregroundStyle(.secondary).disabled(reading)
                }.frame(maxWidth: Self.readingWidth)
            }
            VStack(alignment: .leading, spacing: 12) {
                TextField(
                    (thread?.turns.isEmpty ?? true) ? "Ask anything…" : "Follow up…",
                    text: draftBinding,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(.system(size: OrbitTokens.prose))
                .frame(minWidth: 0, maxWidth: .infinity)
                .lineLimit(1...5)
                .focused($isComposerFocused)
                .onSubmit(submitOrStop)
                HStack(spacing: 6) {
                    if reading {
                        ProgressView().controlSize(.small)
                    } else if model != nil && thread?.hostDeviceID == nil {
                        sourceMenu
                    }
                    if !reading && thread?.hostDeviceID == nil { attachButton }
                    workspaceButton
                    activeTabContextControl
                    Spacer(minLength: 4)
                    if host?.isLocal != false { modelControls }
                    Button(action: submitOrStop) {
                        let isStop = thread?.isRunning == true && trimmedPrompt.isEmpty && chosen.isEmpty && showsStop
                        Image(systemName: isStop ? "stop.fill" : "arrow.up")
                            .accessibilityLabel(isStop ? "Stop" : "Send")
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
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isDropTargeted
                            ? Color.accentColor.opacity(0.75)
                            : colorScheme == .dark
                                ? Color.white.opacity(isComposerFocused ? 0.14 : 0.07)
                                : Color.black.opacity(isComposerFocused ? 0.13 : 0.08),
                        lineWidth: isDropTargeted ? 1.5 : 1
                    )
                    .allowsHitTesting(false)
            }
            .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted, perform: handleDrop)
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.05),
                radius: 10,
                x: 0,
                y: 2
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
        guard canSend else { return }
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

// MARK: - Shared Orbit Ask Turn Components (used by both OrbitAskTabView & OrbitCommandPaletteOverlay)

struct OrbitAskTurnView: View {
    let turn: BrowserAskTurn
    var isRemoteHost: Bool = false
    var bodyFontSize: CGFloat = OrbitTokens.prose
    let answer: (UUID, Bool, String?) -> Void
    var takeOver: (() -> Void)? = nil
    var retry: (() -> Void)? = nil
    var retryBlocker: String? = nil
    /// Allows an approval and trusts its site from then on.
    var allowAlways: ((UUID) -> Void)? = nil

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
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
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: displayPrompt)
                .font(.system(size: bodyFontSize, weight: .semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            if !turn.attachments.isEmpty {
                Label(turn.attachments.map(\.filename).joined(separator: ", "), systemImage: "paperclip")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if !turn.reply.isEmpty {
                OrbitAskMarkdownView(
                    text: turn.reply,
                    bodyFont: .system(size: bodyFontSize),
                    mathFontSize: bodyFontSize + 1
                )
                .lineSpacing(3)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                if turn.state == .done {
                    copyButton.opacity(isHovering || copied ? 1 : 0)
                }
            }

            if let page = turn.attachedPage {
                let sources = page.sources ?? []
                if sources.isEmpty {
                    if let quote = page.selection {
                        receipt(page.displayTitle, quote, page.address, page.tabID)
                    } else {
                        Text(verbatim: page.displayTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    let extra = page.selection != nil && !sources.contains(where: { $0.id == page.tabID })
                    let count = sources.count + (extra ? 1 : 0)
                    DisclosureGroup(count == 1 ? "1 source" : "\(count) sources") {
                        if let quote = page.selection { receipt("Selection", quote, page.address, page.tabID) }
                        ForEach(sources) { source in
                            receipt(source.title, source.excerpt, source.address, source.id)
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }
            if !turn.steps.isEmpty || !turn.reasoning.isEmpty { OrbitAskStepsDisclosure(turn: turn) }
            if !turn.actionReceipts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(turn.actionReceipts) { receipt in
                        OrbitAskReceiptRow(receipt: receipt, showsOpenInFinder: !isRemoteHost)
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
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(copied ? "Copied" : "Copy")
        .help("Copy")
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
            if turn.reply.isEmpty, turn.approval == nil, turn.steps.isEmpty {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.8)
                    Text("Thinking…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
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

/// Compact collapsible single-line tool-call timeline pill with inline file/diff inspection.
struct OrbitAskStepsDisclosure: View {
    let turn: BrowserAskTurn

    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasDetails: Bool { !turn.steps.isEmpty || !turn.reasoning.isEmpty }

    private var activeToolSymbol: String {
        let name = (turn.steps.last?.toolName ?? "").lowercased()
        if name.contains("run") || name.contains("bash") || name.contains("terminal") { return "terminal" }
        if name.contains("write") || name.contains("edit") { return "doc.badge.gearshape" }
        if name.contains("read") || name.contains("workspace") { return "doc.text" }
        if name.contains("browser") || name.contains("snapshot") || name.contains("act") { return "globe" }
        return "wrench.and.screwdriver"
    }

    private var summary: String {
        if turn.state.isRunning, let step = turn.steps.last(where: { !$0.isFinished }) {
            return step.detail.map { "\(step.toolName) · \($0)" } ?? step.toolName
        }
        let count = turn.steps.count
        if count == 0 { return "Reasoning" }
        return count == 1 ? "1 tool call" : "\(count) tool calls"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard hasDetails else { return }
                let animation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.16)
                withAnimation(animation) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if turn.state.isRunning {
                        ProgressView().controlSize(.mini).scaleEffect(0.68)
                    } else {
                        Image(systemName: activeToolSymbol)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: summary)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if hasDetails {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.05), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            if expanded, hasDetails {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(turn.steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            stepStatusGlyph(step)
                                .frame(width: 10, height: 10)
                            Text(verbatim: step.toolName)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.85))
                            if let detail = step.detail, !detail.isEmpty {
                                Text(verbatim: detail)
                                    .font(.system(size: 11, design: detail.hasPrefix("/") ? .monospaced : .default))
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
                    }
                    if !turn.reasoning.isEmpty {
                        Text(verbatim: turn.reasoning)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, turn.steps.isEmpty ? 0 : 3)
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 1)
                }
                .padding(.leading, 6)
            }
        }
    }

    @ViewBuilder
    private func stepStatusGlyph(_ step: BrowserAskStep) -> some View {
        if step.isError {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.red.opacity(0.8))
        } else if step.isFinished {
            Image(systemName: "checkmark")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.tertiary)
        } else {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.6)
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
                    HStack {
                        Text(
                            verbatim: candidate.isLocal
                                ? candidate.name : "\(candidate.name)\(candidate.isReachable ? "" : " (Offline)")")
                    }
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

// MARK: - Unified T3-Style Thread Sidebar

/// Persistent multi-Mac thread sidebar grouping threads by linked Mac (`This Mac`, linked remote Macs)
/// and workspace/project folder, with live `working` / `needs input` / `done` status badges and quick
/// parallel thread launching.
private struct OrbitAskThreadSidebar: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let selectedThreadID: UUID?
    let onSelect: (UUID) -> Void
    let onNewThread: (_ hostDeviceID: UUID?, _ workspacePath: String?) -> Void

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Threads")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    onNewThread(nil, nil)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("New Thread on This Mac")
            }
            .padding(.horizontal, 12)
            .frame(height: OrbitTokens.topbarHeight)

            Divider()

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(ask.hosts, id: \.id) { host in
                        hostSection(host)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
        }
        .background { Color.primary.opacity(0.02) }
    }

    // MARK: - Actions - Sections

    @ViewBuilder
    private func hostSection(_ host: BrowserAskHost) -> some View {
        let workspaceGroups = ask.groups.compactMap { group -> BrowserAskThreadGroup? in
            guard group.hostDeviceID == host.id else { return nil }
            let visible = group.threads.filter { !$0.isArchived }
            guard !visible.isEmpty else { return nil }
            return BrowserAskThreadGroup(
                hostDeviceID: group.hostDeviceID, workspacePath: group.workspacePath, threads: visible)
        }

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: host.symbol)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(verbatim: host.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !host.isLocal {
                    Circle()
                        .fill(host.isReachable ? Color.green.opacity(0.85) : Color.secondary.opacity(0.4))
                        .frame(width: 5.5, height: 5.5)
                }
                Spacer(minLength: 4)
                Button {
                    onNewThread(host.id, nil)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("New thread on \(host.name)")
            }
            .padding(.horizontal, 6)

            if workspaceGroups.isEmpty {
                Text(host.isLocal ? "No threads yet" : "Ready for remote tasks")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
            } else {
                ForEach(workspaceGroups) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        if workspaceGroups.count > 1 || group.workspacePath != nil {
                            HStack(spacing: 4) {
                                Image(systemName: group.workspacePath == nil ? "globe" : "folder")
                                    .font(.system(size: 9.5))
                                Text(verbatim: group.workspaceName ?? String(localized: "Browser"))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.top, 3)
                        }

                        ForEach(group.threads) { item in
                            threadRow(item)
                        }
                    }
                }
            }
        }
    }

    private func threadRow(_ item: BrowserAskThread) -> some View {
        let isSelected = item.id == selectedThreadID
        return Button {
            onSelect(item.id)
        } label: {
            HStack(spacing: 6) {
                statusBadge(for: item)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title.isEmpty ? String(localized: "New Thread") : item.title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let subtitle = rowSubtitle(for: item) {
                        Text(verbatim: subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(item.pendingApproval != nil ? Color.orange : Color.secondary.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Color.primary.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                ask.togglePin(item.id)
            } label: {
                Label(item.isPinned ? "Unpin" : "Pin", systemImage: item.isPinned ? "pin.slash" : "pin")
            }
            Button(role: .destructive) {
                ask.deleteThread(item.id)
            } label: {
                Label("Delete Thread", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func statusBadge(for item: BrowserAskThread) -> some View {
        if item.pendingApproval != nil {
            Circle()
                .fill(Color.orange)
                .frame(width: 7, height: 7)
                .help("Needs input")
        } else if item.isRunning {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.55)
                .frame(width: 9, height: 9)
                .help("Working")
        } else if let last = item.turns.last {
            switch last.state {
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.green.opacity(0.75))
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.red.opacity(0.8))
            case .stopped, .redirected:
                Circle()
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: 6, height: 6)
            case .running:
                ProgressView().controlSize(.mini).scaleEffect(0.55).frame(width: 9, height: 9)
            }
        } else {
            Circle()
                .fill(Color.secondary.opacity(0.25))
                .frame(width: 6, height: 6)
        }
    }

    private func rowSubtitle(for item: BrowserAskThread) -> String? {
        if item.pendingApproval != nil { return String(localized: "Needs input") }
        if item.isRunning {
            if let step = item.runningTurn?.steps.last(where: { !$0.isFinished }) {
                return step.toolName
            }
            return String(localized: "Working")
        }
        return nil
    }
}
