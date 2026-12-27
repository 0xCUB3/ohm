import AppKit
import QuickLook
import SwiftUI

/// The files a finished turn made, under its reply: a click looks inside, and each drags out as the file itself.
struct OrbitAskMadeFilesView: View {
    // MARK: - Static Variables

    private static let maximumShown = 4

    // MARK: - Variables

    let turn: BrowserAskTurn
    let workspacePath: String?

    @Environment(\.orbitAskVisualTabs) private var tabs
    @Environment(\.orbitAskGit) private var git
    @State private var files: [URL] = []
    @State private var previewed: URL?

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(files.prefix(Self.maximumShown), id: \.self) { file in
                row(file)
            }
            if files.count > Self.maximumShown {
                Button("Show All \(files.count) in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(files)
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
            }
        }
        .quickLookPreview($previewed, in: files)
        .task(id: turn.finishedAt) {
            guard turn.finishedAt != nil else { return }
            let (turn, workspacePath) = (turn, workspacePath)
            // What the reply shows is there already.
            let shown = Set(OrbitAskMarkdown.files(in: turn.reply))
            files = await Task.detached(priority: .utility) {
                BrowserAskMadeFiles(of: turn, workspacePath: workspacePath).urls
                    .filter { !shown.contains($0.path(percentEncoded: false)) }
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
        Button {
            if file.opensAsPage, let open = tabs.open { open(file) } else { previewed = file }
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
            Group {
                Button("Quick Look", systemImage: "eye") { previewed = file }
                if let git, let change {
                    Button("Show Changes", systemImage: "plus.forwardslash.minus") { git.show(change) }
                }
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            }
            .labelStyle(.titleAndIcon)
        }
        .accessibilityIdentifier("orbit-ask-made-file")
    }
}
