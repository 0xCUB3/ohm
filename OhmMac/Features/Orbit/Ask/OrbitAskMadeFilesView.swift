import AppKit
import OhmCore
import SwiftUI

/// The files a finished turn made, under its reply: pictures show as thumbnails, and other files open or drag out.
struct OrbitAskMadeFilesView: View {
    // MARK: - Static Variables

    private static let maximumShown = 4

    // MARK: - Variables

    let turn: BrowserAskTurn
    let workspacePath: String?

    @Environment(\.orbitAskVisualTabs) private var tabs
    @Environment(\.orbitAskGit) private var git
    @Environment(\.orbitQuickLookPreview) private var quickLookPreview
    @State private var files: [URL] = []

    private var pictureFiles: [URL] {
        files.filter { ChatFileLink.isImagePath($0.path) }
    }

    private var otherFiles: [URL] {
        files.filter { !ChatFileLink.isImagePath($0.path) }
    }

    // MARK: - Body

    var body: some View {
        let pictures = pictureFiles
        let others = otherFiles
        VStack(alignment: .leading, spacing: 6) {
            if !pictures.isEmpty {
                OrbitAskViewedImagesView(
                    images: pictures.map { OrbitAskPictureItem(name: $0.lastPathComponent, source: $0.path) },
                    maxHeight: 112, singleMaxHeight: 160
                )
                .accessibilityIdentifier("orbit-ask-made-pictures")
            }
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(others.prefix(Self.maximumShown), id: \.self) { file in
                        row(file)
                    }
                    if others.count > Self.maximumShown {
                        Button("Show All \(others.count) in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting(others)
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                    }
                }
            }
        }
        .task(id: turn.finishedAt) {
            guard turn.finishedAt != nil else { return }
            let (turn, workspacePath) = (turn, workspacePath)
            // What the reply already embeds or links as a picture is shown inline.
            let shown = OrbitAskMarkdown.shownPaths(in: turn.reply, workspacePath: workspacePath)
            files = await Task.detached(priority: .utility) {
                // BrowserAskMadeFiles resolves symlinks, including the Mac's /tmp and /var aliases.
                let inline = Set(
                    shown.map { URL(filePath: $0, directoryHint: .notDirectory).resolvingSymlinksInPath() })
                return BrowserAskMadeFiles(of: turn, workspacePath: workspacePath).urls.filter { !inline.contains($0) }
            }.value
        }
    }

    // MARK: - Subviews

    @State private var icons: [String: NSImage] = [:]

    /// A tab opens what it can show and the preview the rest, so a script an agent wrote never runs from here.
    /// One that isn't committed yet has its changes beside it.
    private func row(_ file: URL) -> some View {
        let change = git?.change(at: file)
        return HStack(spacing: 6) {
            pill(file, change: change)
            if let git, let change {
                Button {
                    git.show(change)
                } label: {
                    HStack(spacing: 5) {
                        if let added = change.additions, let removed = change.deletions, added + removed > 0 {
                            OrbitAskLineCounts(lines: .init(added: added, removed: removed))
                        }
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 30)
                }
                .buttonStyle(OrbitPressButtonStyle(cornerRadius: 8, showsHoverFill: true))
                .help("Show Changes").accessibilityLabel("Show Changes")
                .accessibilityIdentifier("orbit-ask-made-file-changes")
            }
        }
    }

    private func pill(_ file: URL, change: GitChangedFile?) -> some View {
        let opensInTab = ChatFileLink(url: file)?.opensInBrowserTab == true
        return Button {
            if opensInTab, let open = tabs.open {
                open(file)
            } else if NSEvent.modifierFlags.contains(.option) {
                quickLookPreview?(file, in: otherFiles)
            } else if OrbitAskFileSafety.assess(url: file).allowsEditor {
                OrbitAskEditorStore.shared.open(file, workspacePath: workspacePath)
            } else {
                OrbitAskEditorStore.shared.revealInFinder(file)
            }
        } label: {
            HStack(spacing: 8) {
                Group {
                    if let icon = icons[file.path] {
                        Image(nsImage: icon).resizable()
                    } else {
                        Image(systemName: "doc").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
                Text(verbatim: file.lastPathComponent)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .task(id: file.path) {
            let path = file.path
            guard icons[path] == nil else { return }
            let icon = await Task.detached(priority: .utility) {
                NSWorkspace.shared.icon(forFile: path)
            }.value
            icons[path] = icon
        }
        .buttonStyle(.plain)
        .help(file.path)
        .onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() }
        .contextMenu {
            OrbitAskFileContextMenuItems(
                file: file,
                workspacePath: workspacePath,
                onOpenInTab: opensInTab ? tabs.open.map { open in { open(file) } } : nil,
                onQuickLook: { quickLookPreview?(file, in: otherFiles) },
                onShowChanges: change.flatMap { changed in git.map { g in { g.show(changed) } } }
            )
        }
        .accessibilityIdentifier("orbit-ask-made-file")
    }
}
