import AppKit
import OhmAgentRuntime
import SwiftUI

extension EnvironmentValues {
    /// The repository of the chat on screen, for its files to open their changes.
    @Entry var orbitAskGit: OrbitAskGitModel?
}

extension GitDiffLineKind {
    /// What a line lies on, and its numbers.
    @MainActor
    fileprivate var ground: (line: Color, gutter: Color) {
        switch self {
        case .added: (Color(OrbitCodeText.added).opacity(0.12), Color(OrbitCodeText.added).opacity(0.22))
        case .removed: (Color(OrbitCodeText.removed).opacity(0.12), Color(OrbitCodeText.removed).opacity(0.22))
        case .hunkHeader: (Color.primary.opacity(0.04), Color.primary.opacity(0.04))
        case .context, .note: (.clear, .clear)
        }
    }

    fileprivate var mark: String {
        switch self {
        case .added: "+"
        case .removed: "−"
        case .context, .hunkHeader, .note: ""
        }
    }
}

// MARK: - Header

/// The branch a chat works on, how much of it isn't committed, and its pull request. Nothing without a repository.
struct OrbitAskGitPill: View {
    // MARK: - Static Variables

    private static let longestName = 32

    // MARK: - Variables

    let git: OrbitAskGitModel
    var height = OrbitTokens.titlebarControlSize

    @Environment(\.appearsActive) private var appearsActive

    // MARK: - Body

    var body: some View {
        if let snapshot = git.snapshot {
            let request = git.pullRequest
            Button {
                git.tab = .changes
            } label: {
                HStack(spacing: 7) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch").imageScale(.small).foregroundStyle(.secondary)
                        Text(verbatim: Self.short(snapshot.name)).truncationMode(.middle)
                    }
                    if !snapshot.files.isEmpty {
                        OrbitAskLineCounts(lines: .init(added: snapshot.additions, removed: snapshot.deletions))
                    }
                    if let request {
                        HStack(spacing: 4) {
                            Circle().fill(request.checksTone?.color ?? Color.secondary).frame(width: 6, height: 6)
                            Text(verbatim: "#\(request.number)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .fixedSize()
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: height)
            }
            .buttonStyle(OrbitPressButtonStyle(pressedScale: 1, cornerRadius: height / 2, showsHoverFill: true))
            .modifier(OrbitTabStripSurface(isShown: true, isInteractive: true))
            .help("Worktree and Pull Request")
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("orbit-ask-git")
            // Checks end without anything happening here.
            .task(id: appearsActive && request?.activity.checksPending == true) {
                while appearsActive, git.pullRequest?.activity.checksPending == true {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    await git.lookForPullRequest(again: true)
                }
            }
        }
    }

    // MARK: - Actions

    private static func short(_ name: String) -> String {
        guard name.count > longestName else { return name }
        return name.prefix(longestName / 2 - 1) + "…" + name.suffix(longestName / 2)
    }
}

// MARK: - Sheet

/// What the chat's checkout changed, the repository's other checkouts, and the branch's pull request.
struct OrbitAskGitReviewSheet: View {
    // MARK: - Types

    /// What the review does to the chat it belongs to.
    struct Actions {
        /// Adds words to the message being written.
        let write: (String) -> Void
        /// Opens a page in Ohm.
        let openPage: (URL) -> Void
        /// Has the chat work in another folder, or nil while it can't.
        let switchFolder: ((String) -> Void)?
        /// Starts a chat in a folder.
        let startChat: (String) -> Void
        /// Whether some chat's agent works in a folder now.
        let isBusy: (String) -> Bool
    }

    // MARK: - Variables

    @Bindable var git: OrbitAskGitModel
    let actions: Actions

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch git.tab ?? .changes {
                case .changes: OrbitAskGitChanges(git: git, write: write)
                case .worktrees: OrbitAskGitWorktrees(git: git, actions: closing)
                case .pullRequest: OrbitAskGitPullRequest(git: git, write: write, openPage: closing.openPage)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let failure = git.failure {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(OhmStatusTone.danger.color)
                    Text(verbatim: failure).lineLimit(2).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button("Dismiss") { git.failure = nil }
                }
                .font(.callout)
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .frame(
            minWidth: 720, idealWidth: 960, maxWidth: .infinity, minHeight: 440, idealHeight: 640, maxHeight: .infinity
        )
        .presentationSizing(.fitted)
        .background { OrbitAskResizableSheet() }
        .onAppear { git.refresh() }
        .accessibilityIdentifier("orbit-ask-git-review")
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                Text(verbatim: git.snapshot?.name ?? "").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    .help(Text(verbatim: git.repository?.root ?? ""))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Picker("Show", selection: Binding(get: { git.tab ?? .changes }, set: { git.tab = $0 })) {
                ForEach(git.tabs, id: \.self) { tab in
                    switch tab {
                    case .changes: Text("Changes")
                    case .worktrees: Text("Worktrees")
                    case .pullRequest: Text("Pull Request")
                    }
                }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            HStack(spacing: 8) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    git.refresh()
                    Task { await git.lookForPullRequest(again: true) }
                    Task { await git.readWorktrees() }
                }
                .labelStyle(.iconOnly).buttonStyle(BrowserFieldButtonStyle()).help("Refresh")
                .keyboardShortcut("r", modifiers: .command)
                Button("Done") { git.tab = nil }.keyboardShortcut(.cancelAction)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    // MARK: - Actions

    private func write(_ prompt: String) {
        git.tab = nil
        actions.write(prompt)
    }

    /// The same, but that leaving for somewhere else closes the review.
    private var closing: Actions {
        Actions(
            write: write,
            openPage: {
                git.tab = nil
                actions.openPage($0)
            },
            switchFolder: actions.switchFolder,
            startChat: {
                git.tab = nil
                actions.startChat($0)
            },
            isBusy: actions.isBusy)
    }
}

/// Lets the person size the sheet it lies in, which SwiftUI keeps at one size.
private struct OrbitAskResizableSheet: NSViewRepresentable {
    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.styleMask.insert(.resizable)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> NSView { Probe() }

    func updateNSView(_ view: NSView, context: Context) {}
}

// MARK: - Changes

/// The files that aren't as the last commit has them, beside the lines of the one selected.
private struct OrbitAskGitChanges: View {
    // MARK: - Types

    private struct DiffKey: Equatable {
        let file: GitChangedFile?
        let revision: Int
    }

    // MARK: - Variables

    @Bindable var git: OrbitAskGitModel
    let write: (String) -> Void

    @State private var diff: GitFileDiff?

    private var files: [GitChangedFile] { git.snapshot?.files ?? [] }
    private var selected: GitChangedFile? { files.first { $0.path == git.selection } }

    // MARK: - Body

    var body: some View {
        if let snapshot = git.snapshot, !snapshot.files.isEmpty {
            HSplitView {
                list(of: snapshot).frame(minWidth: 280, idealWidth: 300, maxWidth: 480)
                detail.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
            }
            .onChange(of: files.map(\.path), initial: true) {
                if selected == nil { git.selection = files.first?.path }
            }
            .task(id: DiffKey(file: selected, revision: git.revision)) { await read() }
        } else {
            ContentUnavailableView("No Changes", systemImage: "checkmark.circle")
        }
    }

    private func list(of snapshot: GitSnapshot) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Toggle(sources: staging(of: snapshot.files), isOn: \.self) {
                    Text("^[\(snapshot.files.count) File](inflect: true)").fontWeight(.medium)
                }
                .toggleStyle(.checkbox).help(snapshot.files.allSatisfy(\.isWhollyStaged) ? "Unstage All" : "Stage All")
                Spacer(minLength: 8)
                OrbitAskLineCounts(lines: .init(added: snapshot.additions, removed: snapshot.deletions))
            }
            .padding(.leading, 18).padding(.trailing, 16).padding(.vertical, 8)
            Divider()
            List(snapshot.files, selection: $git.selection) { file in
                row(file).contextMenu { menu(for: file) }
            }
            .listStyle(.inset).scrollContentBackground(.hidden)
            .accessibilityIdentifier("orbit-ask-git-files")
            if snapshot.isCut {
                Text("Only the first \(snapshot.files.count) files are listed.")
                    .font(.caption).foregroundStyle(.secondary).padding(8)
            }
            Divider()
            Button("Review Diff with Agent", systemImage: "sparkles") { write(snapshot.reviewPrompt) }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity).padding(12)
                .accessibilityIdentifier("orbit-ask-git-review-diff")
        }
    }

    private func row(_ file: GitChangedFile) -> some View {
        HStack(spacing: 8) {
            Toggle(sources: staging(of: [file]), isOn: \.self) { Text("Staged") }
                .toggleStyle(.checkbox).labelsHidden()
                .help(file.isWhollyStaged ? "Unstage" : "Stage")
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                if !file.folder.isEmpty {
                    Text(verbatim: file.folder).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            OrbitAskGitFileMarks(file: file)
        }
        .padding(.vertical, 2)
        .help(Text(verbatim: file.paths.reversed().joined(separator: " → ")))
    }

    private func menu(for file: GitChangedFile) -> some View {
        Group {
            if !file.isWhollyStaged {
                Button("Stage", systemImage: "plus.circle") { git.setStaged(true, [file]) }
            }
            if file.isStaged {
                Button("Unstage", systemImage: "minus.circle") { git.setStaged(false, [file]) }
            }
            Divider()
            if let place = place(of: file) {
                Button("Reveal in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([place])
                }
                .disabled(file.worktree == "D")
                Button("Copy Path", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(place.path) }
            }
        }
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private var detail: some View {
        if let file = selected {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(verbatim: file.paths.reversed().joined(separator: " → "))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Menu("More actions", systemImage: "ellipsis") { menu(for: file) }
                        .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly)
                        .buttonStyle(BrowserFieldButtonStyle()).fixedSize()
                }
                .padding(.horizontal, 12).frame(height: 34)
                Divider()
                if let diff { OrbitAskGitDiff(file: file, diff: diff) } else { Color.clear }
            }
        } else {
            Color.clear
        }
    }

    // MARK: - Actions

    /// Whether some of `files` is staged, and whether all of it is: a box between the two is half full.
    private func staging(of files: [GitChangedFile]) -> [Binding<Bool>] {
        [
            Binding(get: { files.contains(where: \.isStaged) }, set: { _ in }),
            Binding(get: { files.allSatisfy(\.isWhollyStaged) }, set: { git.setStaged($0, files) }),
        ]
    }

    private func place(of file: GitChangedFile) -> URL? {
        git.repository.map { URL(filePath: $0.root, directoryHint: .isDirectory).appending(path: file.path) }
    }

    private func read() async {
        guard let file = selected, let repository = git.repository else {
            diff = nil
            return
        }
        do {
            let read = try await repository.diff(of: file)
            try Task.checkCancellation()
            if read != diff { diff = read }
        } catch is CancellationError {
        } catch {
            diff = nil
            git.failure = error.localizedDescription
        }
    }
}

/// How many lines of a file changed and how, in colors that would drown on the row selected.
private struct OrbitAskGitFileMarks: View {
    let file: GitChangedFile

    @Environment(\.backgroundProminence) private var background

    var body: some View {
        let isSelected = background == .increased
        HStack(spacing: 8) {
            if let added = file.additions, let removed = file.deletions, added + removed > 0 {
                let counts = OrbitAskLineCounts(lines: .init(added: added, removed: removed))
                if isSelected { counts.hidden().overlay { Rectangle().fill(.primary).mask { counts } } } else { counts }
            }
            Text(verbatim: String(file.status.letter))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(file.status.tone.color))
                .frame(width: 12)
                .help(Text(verbatim: file.status.title))
                .accessibilityLabel(Text(verbatim: file.status.title))
        }
    }
}

// MARK: - Diff

/// A file's changed lines on green and red, with their numbers before and after.
private struct OrbitAskGitDiff: View {
    // MARK: - Static Variables

    private static let size: CGFloat = 12
    /// Coloring more than this takes longer than a person should wait for a file.
    private static let mostColored = 2_500

    // MARK: - Variables

    let file: GitChangedFile
    let diff: GitFileDiff

    // MARK: - Body

    var body: some View {
        if diff.isBinary {
            ContentUnavailableView("Not a Text File", systemImage: "doc")
        } else if diff.hunks.isEmpty {
            ContentUnavailableView("No Changed Lines", systemImage: "doc")
        } else {
            let lines = diff.lines
            let colored = colored(lines)
            let digits = String(lines.reduce(1) { max($0, $1.old ?? 0, $1.new ?? 0) }).count
            let gutter = CGFloat(max(2, digits)) * 7.4 + 10
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(lines) { line in
                        row(line, text: colored[line.id] ?? AttributedString(line.text), gutter: gutter)
                    }
                    if diff.isCut {
                        Text("The rest of this file’s changes aren’t shown.")
                            .font(.caption).foregroundStyle(.secondary).padding(12)
                    }
                }
            }
            .id(file.path)
            .accessibilityIdentifier("orbit-ask-git-diff")
        }
    }

    private func row(_ line: GitDiffLine, text: AttributedString, gutter: CGFloat) -> some View {
        let ground = line.kind.ground
        let isAside = line.kind == .hunkHeader || line.kind == .note
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                number(line.old).frame(width: gutter, alignment: .trailing)
                number(line.new).frame(width: gutter, alignment: .trailing)
            }
            .padding(.trailing, 8)
            Text(verbatim: line.kind.mark).foregroundStyle(.secondary).frame(width: 18)
            Text(text)
                .foregroundStyle(isAside ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
        }
        .font(.system(size: Self.size, design: .monospaced))
        .padding(.vertical, isAside ? 4 : 1.5)
        .background(alignment: .leading) {
            HStack(spacing: 0) {
                ground.gutter.frame(width: gutter * 2 + 8)
                ground.line
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy Line", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(line.text) }
                .labelStyle(.titleAndIcon)
        }
        .accessibilityElement(children: .combine)
    }

    private func number(_ number: Int?) -> some View {
        Text(verbatim: number.map(String.init) ?? "").font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.tertiary)
    }

    // MARK: - Actions

    /// The lines in their language's colors, which one line alone wouldn't tell.
    private func colored(_ lines: [GitDiffLine]) -> [Int: AttributedString] {
        guard lines.count <= Self.mostColored else { return [:] }
        let code = lines.filter { $0.kind != .hunkHeader && $0.kind != .note }
        let whole = code.map(\.text).joined(separator: "\n")
        guard let text = OrbitCodeText.code(whole, in: .ofFile(file.path), size: Self.size).first else { return [:] }
        var start = 0
        var colored: [Int: AttributedString] = [:]
        for line in code {
            let length = min(line.text.utf16.count, max(0, text.length - start))
            var words = AttributedString()
            text.enumerateAttribute(.foregroundColor, in: NSRange(location: min(start, text.length), length: length)) {
                color, range, _ in
                var part = AttributedString((text.string as NSString).substring(with: range))
                part.foregroundColor = (color as? NSColor).map(Color.init(nsColor:))
                words += part
            }
            colored[line.id] = words
            start += line.text.utf16.count + 1
        }
        return colored
    }
}

// MARK: - Worktrees

/// The repository's checkouts, with ways to work in another and to make one.
private struct OrbitAskGitWorktrees: View {
    // MARK: - Types

    /// Where a new checkout starts.
    private enum Start: Hashable { case head, origin }

    /// What making a checkout has come to, or nil before the person asked for one.
    private enum Making { case naming, working }

    // MARK: - Variables

    let git: OrbitAskGitModel
    let actions: OrbitAskGitReviewSheet.Actions

    @State private var search = ""
    @State private var making: Making?
    @State private var name = ""
    @State private var start = Start.head
    @State private var removed: GitWorktree?
    @FocusState private var isNaming: Bool

    private var shown: [GitWorktree] {
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return git.worktrees }
        return git.worktrees.filter {
            $0.name.localizedCaseInsensitiveContains(words) || $0.path.localizedCaseInsensitiveContains(words)
        }
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Search", text: $search, prompt: Text("Search \(git.worktrees.count) Worktrees"))
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Spacer(minLength: 8)
                Button("New Worktree…", systemImage: "plus") {
                    making = .naming
                    isNaming = true
                }
                .disabled(making != nil).accessibilityIdentifier("orbit-ask-git-new-worktree")
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if making != nil {
                form
                Divider()
            }
            List(shown) { row($0) }
                .listStyle(.inset).scrollContentBackground(.hidden)
                .accessibilityIdentifier("orbit-ask-git-worktrees")
        }
        .task(id: git.repository) {
            await git.readWorktrees()
            await git.countChanges()
        }
        .confirmationDialog(
            "Remove Worktree?", isPresented: .isPresent($removed), titleVisibility: .visible, presenting: removed
        ) { worktree in
            Button("Remove", role: .destructive) { Task { await git.remove(worktree) } }
            Button("Cancel", role: .cancel) {}
        } message: { worktree in
            if let branch = worktree.branch {
                Text("The folder “\(AskFolder.short(worktree.path))” is deleted. The branch \(branch) stays.")
            } else {
                Text("The folder “\(AskFolder.short(worktree.path))” is deleted.")
            }
        }
    }

    private var form: some View {
        HStack(spacing: 8) {
            TextField("Name", text: $name, prompt: Text("What is it for?"))
                .textFieldStyle(.roundedBorder).focused($isNaming)
            Picker("Start From", selection: $start) {
                Text("Current Commit").tag(Start.head)
                Text("Latest from Origin").tag(Start.origin)
            }
            .fixedSize()
            Button("Cancel") { making = nil }
            Button("New Chat Here") { add(then: actions.startChat) }
            if let switchFolder = actions.switchFolder {
                Button("Create and Switch") { add(then: switchFolder) }.keyboardShortcut(.defaultAction)
            }
            if making == .working { ProgressView().controlSize(.small) }
        }
        .disabled(making == .working)
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func row(_ worktree: GitWorktree) -> some View {
        let changes = git.changeCounts[worktree.path]
        return HStack(spacing: 10) {
            Image(systemName: worktree.isCurrent ? "checkmark" : "arrow.triangle.branch")
                .fontWeight(worktree.isCurrent ? .semibold : .regular)
                .foregroundStyle(worktree.isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                .frame(width: 18)
                .accessibilityLabel(worktree.isCurrent ? "Current" : "")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: worktree.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if worktree.isMain { mark("Main") }
                    if worktree.isDetached { mark("Detached") }
                    if worktree.isLocked { mark("Locked") }
                    if worktree.isMissing { mark("Missing") }
                    if worktree.isMerged { mark("Merged") }
                }
                Text(verbatim: AskFolder.short(worktree.path)).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let changes, changes > 0 {
                Text("^[\(changes) Change](inflect: true)").font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            if worktree.canOpen {
                if !worktree.isCurrent, let switchFolder = actions.switchFolder {
                    Button("Switch Here") { switchFolder(worktree.path) }
                }
                Button("New Chat Here") { actions.startChat(worktree.path) }
            }
            Menu("More actions", systemImage: "ellipsis") { menu(for: worktree, changes: changes) }
                .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly)
                .buttonStyle(BrowserFieldButtonStyle()).fixedSize()
        }
        .controlSize(.small)
        .padding(.vertical, 5)
        .contextMenu { menu(for: worktree, changes: changes) }
        .help(Text(verbatim: worktree.path))
        .accessibilityElement(children: .contain)
    }

    private func menu(for worktree: GitWorktree, changes: Int?) -> some View {
        Group {
            Button("Reveal in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([
                    URL(filePath: worktree.path, directoryHint: .isDirectory)
                ])
            }
            .disabled(worktree.isMissing)
            Button("Copy Path", systemImage: "doc.on.doc") { OrbitAskMarkdownView.copyString(worktree.path) }
            Divider()
            Button("Remove…", systemImage: "trash", role: .destructive) {
                if actions.isBusy(worktree.path) {
                    git.failure = OrbitAskGitFailure.agentIsWorking.localizedDescription
                } else {
                    removed = worktree
                }
            }
            .disabled(!worktree.canRemove(changes: changes))
        }
        .labelStyle(.titleAndIcon)
    }

    /// Not called `tag`, which every view has one of already, and which then takes the whole view for itself.
    private func mark(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1).background(.fill.tertiary, in: Capsule()).fixedSize()
    }

    // MARK: - Actions

    private func add(then use: @escaping (String) -> Void) {
        making = .working
        Task {
            let folder = await git.addWorktree(named: name, from: start == .origin ? .origin : .head)
            making = folder == nil ? .naming : nil
            guard let folder else { return }
            name = ""
            use(folder)
        }
    }
}

// MARK: - Pull Request

/// The branch's pull request: where it stands, its checks, and what was said on it.
private struct OrbitAskGitPullRequest: View {
    // MARK: - Static Variables

    private static let mostRemarks = 12
    /// More checks than this and those that passed fold away, so what was said isn't far below them.
    private static let mostChecks = 8

    // MARK: - Variables

    let git: OrbitAskGitModel
    let write: (String) -> Void
    let openPage: (URL) -> Void

    @State private var showsPassed = false

    // MARK: - Body

    var body: some View {
        Group {
            switch git.lookup {
            case .looking: ProgressView().controlSize(.small)
            case .found(let request): page(of: request)
            case .none:
                ContentUnavailableView {
                    Label("No Pull Request for This Branch", systemImage: "arrow.triangle.pull")
                } actions: {
                    if let snapshot = git.snapshot, snapshot.branch != nil {
                        Button("Ask Agent to Open PR") { write(snapshot.openPullRequestPrompt) }
                            .buttonStyle(.borderedProminent).accessibilityIdentifier("orbit-ask-git-open-pr")
                    }
                }
            case .notOnGitHub:
                ContentUnavailableView("Not on GitHub", systemImage: "arrow.triangle.pull")
            case .toolMissing:
                ContentUnavailableView(
                    "GitHub CLI Not Installed", systemImage: "terminal",
                    description: Text("Install it with “brew install gh” to see pull requests here."))
            case .signedOut:
                ContentUnavailableView(
                    "Not Signed In to GitHub", systemImage: "person.crop.circle.badge.questionmark",
                    description: Text("Run “gh auth login” in Terminal to see pull requests here."))
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Couldn’t Reach GitHub", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(verbatim: reason)
                } actions: {
                    Button("Try Again") { Task { await git.lookForPullRequest(again: true) } }
                }
            }
        }
        .task { await git.lookForPullRequest(again: true) }
    }

    private func page(of request: GitPullRequest) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    summary(of: request)
                    if !request.checks.isEmpty { checks(of: request) }
                    if !request.remarks.isEmpty { remarks(of: request) }
                }
                .padding(20).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
            }
            Divider()
            HStack(spacing: 8) {
                Button("Open on GitHub", systemImage: "arrow.up.right.square") { openPage(request.url) }
                Spacer(minLength: 8)
                Button("Watch PR", systemImage: "bell") { write(request.watchPrompt) }
                    .disabled(request.activity.state != .open)
                Button("Review with Agent", systemImage: "sparkles") { write(request.reviewPrompt) }
                Button("Ask Agent to Address Feedback", systemImage: "text.bubble") { write(request.feedbackPrompt) }
                    .buttonStyle(.borderedProminent)
                    .disabled(request.remarks.isEmpty && request.checksTone != .danger)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .accessibilityIdentifier("orbit-ask-git-pull-request")
    }

    private func summary(of request: GitPullRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: request.title).font(.title3.weight(.semibold)).textSelection(.enabled)
                Text(verbatim: "#\(request.number)").font(.title3).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                badge(request.standing.title, symbol: request.standing.symbol, tone: request.standing.tone)
                if let decision = request.decision { badge(decision.title, symbol: nil, tone: decision.tone) }
                Text(verbatim: "\(request.head) → \(request.base)")
                    .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                OrbitAskLineCounts(lines: .init(added: request.additions, removed: request.deletions))
                Text("^[\(request.changedFiles) File](inflect: true)").font(.caption).foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
    }

    private func checks(of request: GitPullRequest) -> some View {
        let all = request.checks
        let folded = all.count > Self.mostChecks && !showsPassed ? all.filter { !$0.isFailure && !$0.isPending } : []
        return section("Checks") {
            ForEach(Array(all.dropLast(folded.count).enumerated()), id: \.offset) { _, check in
                let page = (check.detailsURL ?? check.targetURL).flatMap(URL.init(string:))
                Button {
                    page.map(openPage)
                } label: {
                    HStack(spacing: 8) {
                        icon(of: check)
                        Text(verbatim: check.displayName).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if page != nil {
                            Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 1, showsHoverFill: page != nil))
                .disabled(page == nil)
            }
            .padding(.horizontal, -8)
            if !folded.isEmpty {
                Button {
                    showsPassed = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(OhmStatusTone.success.color)
                        Text("\(folded.count) Passed")
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 1, showsHoverFill: true))
                .padding(.horizontal, -8)
            }
        }
    }

    private func icon(of check: OhmPRCheckRun) -> some View {
        let (symbol, tone, title): (String, OhmStatusTone, LocalizedStringKey) =
            check.isFailure
            ? ("xmark.circle.fill", .danger, "Failed")
            : check.isPending
                ? ("clock.fill", .warning, "Pending") : ("checkmark.circle.fill", .success, "Passed")
        return Image(systemName: symbol).foregroundStyle(tone.color).accessibilityLabel(title)
    }

    private func remarks(of request: GitPullRequest) -> some View {
        section("Conversation") {
            ForEach(request.remarks.prefix(Self.mostRemarks)) { remark in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: remark.author).fontWeight(.medium)
                        if let verdict = remark.verdict { badge(verdict.title, symbol: nil, tone: verdict.tone) }
                        if let date = remark.date {
                            Text(date, format: .relative(presentation: .named)).font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !remark.text.isEmpty {
                        Text(verbatim: remark.text).foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func section(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(_ title: String, symbol: String?, tone: OhmStatusTone?) -> some View {
        let color = tone?.color ?? Color.secondary
        return HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(verbatim: title)
        }
        .font(.caption.weight(.medium)).foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(color.opacity(0.12), in: Capsule()).fixedSize()
    }
}
