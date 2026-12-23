import OhmCore
import SwiftUI

/// The first lines of the note that tracks a Space's work, as a section of its start page under the note's own title. It
/// follows the file, and a click opens the whole of it.
struct BrowserStartPageNote: View {
    // MARK: - Types

    private struct Reading: Equatable, Sendable {
        var isFolderThere = true
        var file: URL?
        var lines: [String] = []
        var changedAt: Date?
    }

    // MARK: - Variables

    let folder: SpaceFolder
    let headingFont: Font
    let editSpace: () -> Void

    @State private var reading: Reading?

    // MARK: - Body

    var body: some View {
        // The stack is there before the note is read, for the reading to belong to.
        VStack(alignment: .leading, spacing: 0) { content }.task(id: folder) {
            reading = nil
            while !Task.isCancelled {
                let (folder, last) = (folder, reading)
                let next = await Task.detached(priority: .utility) { Self.read(folder, after: last) }.value
                if next != reading { reading = next }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let reading {
            if !reading.isFolderThere {
                missing("“\(folder.name)” isn’t there anymore.", action: "Choose Folder…")
            } else if let file = reading.file {
                let title = reading.lines.first.flatMap { $0.hasPrefix("# ") ? String($0.dropFirst(2)) : nil }
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: title ?? file.deletingPathExtension().lastPathComponent).font(headingFont).lineLimit(
                        1)
                    Button {
                        #if os(macOS)
                            NSWorkspace.shared.open(file)
                        #endif
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            let lines = reading.lines.dropFirst(title == nil ? 0 : 1)
                            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                Self.text(of: line)
                                    .lineLimit(2)
                                    .padding(.top, index > 0 && line.hasPrefix("#") ? 8 : 0)
                            }
                            if lines.isEmpty { Text("Nothing here yet").foregroundStyle(.secondary) }
                        }
                        .multilineTextAlignment(.leading)
                        .padding(.vertical, 12)
                        .modifier(BrowserStartPageCard())
                    }
                    .buttonStyle(.plain)
                    .help("Open \(file.lastPathComponent)")
                    .accessibilityIdentifier("start-page-note")
                }
            } else if let note = folder.note {
                missing("“\(note)” isn’t in “\(folder.name)” anymore.", action: "Choose Note…")
            }
        }
    }

    // MARK: - Subviews

    private func missing(_ text: LocalizedStringKey, action: LocalizedStringKey) -> some View {
        HStack {
            Label(text, systemImage: "folder.badge.questionmark").foregroundStyle(.secondary)
            Button(action, action: editSpace)
        }
    }

    // MARK: - Actions - Reading

    nonisolated private static func read(_ folder: SpaceFolder, after last: Reading?) -> Reading {
        var next = last ?? Reading()
        next.isFolderThere = folder.isThere
        next.file = folder.noteURL
        if next.file == nil {
            (next.lines, next.changedAt) = ([], nil)
        } else if let preview = folder.preview(ifChangedSince: next.changedAt) {
            (next.lines, next.changedAt) = (preview.lines, preview.changedAt)
        }
        return next
    }

    /// One Markdown line as text: a heading bold, a list item with its mark, a table's row in a line, and links and
    /// emphasis as they read.
    private static func text(of line: String) -> Text {
        var line = line.trimmingCharacters(in: .whitespaces)
        let isHeading = line.hasPrefix("#")
        if isHeading { line = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
        if line.hasPrefix("|") {
            let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            line = cells.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        for (mark, shown) in [
            ("- [ ] ", "☐ "), ("- [x] ", "☑ "), ("- [X] ", "☑ "), ("- ", "• "), ("* ", "• "), ("+ ", "• "), ("> ", ""),
        ] where line.hasPrefix(mark) {
            line = shown + line.dropFirst(mark.count)
            break
        }
        let words = try? AttributedString(
            markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(words ?? AttributedString(line)).font(isHeading ? .headline : .body)
    }
}
