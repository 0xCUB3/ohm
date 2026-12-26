import OhmCore
import SwiftUI

/// A folder's icon: the one the person chose, else its own, else a folder.
struct OrbitAskFolderIcon: View {
    // MARK: - Variables

    let entry: ChatFolder
    var size: CGFloat = 15

    // MARK: - Body

    var body: some View {
        Group {
            if entry.settings.symbol == nil, let icon = Self.image(entry.icon) {
                icon.resizable().scaledToFit().clipShape(.rect(cornerRadius: size / 5))
            } else {
                Image(systemName: entry.settings.symbol ?? "folder").font(.system(size: size * 0.87))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The picture 16 points wide, which a menu shows as it is.
    private static func image(_ data: Data?) -> Image? {
        #if os(macOS)
            guard let data, let icon = NSImage(data: data) else { return nil }
            icon.size = NSSize(width: 16, height: 16)
            return Image(nsImage: icon)
        #else
            return data.flatMap { UIImage(data: $0, scale: 3) }.map(Image.init(uiImage:))
        #endif
    }
}

/// How the list shows a Space's chats, once they are in more than one folder: by folder or not, and all or one folder's.
struct OrbitAskFolderFilter: View {
    // MARK: - Static Variables

    static let groupsKey = "ohm.ask.groupsByFolder"

    // MARK: - Variables

    let ask: AskSessionStore
    let choices: [AskFolderGroup]

    @AppStorage(groupsKey) private var groupsByFolder = false

    private var shown: Binding<String?> {
        Binding(
            get: { choices.contains { $0.id == ask.shownFolder } ? ask.shownFolder : nil },
            set: { ask.shownFolder = $0 })
    }

    // MARK: - Body

    var body: some View {
        Button("Group by Folder", systemImage: groupsByFolder ? "rectangle.grid.1x2.fill" : "rectangle.grid.1x2") {
            groupsByFolder.toggle()
        }
        .labelStyle(.iconOnly)
        .help("Group by Folder")
        .accessibilityAddTraits(groupsByFolder ? .isSelected : [])
        .accessibilityIdentifier("orbit-ask-folder-groups")
        Menu {
            Picker("Show", selection: shown) {
                Label("All Folders", systemImage: "tray.full").tag(String?.none)
                ForEach(choices) { group in
                    Label {
                        Text(verbatim: group.folder.map(ask.name) ?? String(localized: "No Folder"))
                    } icon: {
                        if let folder = group.folder {
                            OrbitAskFolderIcon(entry: ask.entry(of: folder))
                        } else {
                            Image(systemName: "circle.slash")
                        }
                    }
                    .tag(Optional(group.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .labelStyle(.titleAndIcon)
        } label: {
            Label(
                "Folders",
                systemImage: shown.wrappedValue == nil
                    ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
            )
            .labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .help("Show by Folder")
        .accessibilityIdentifier("orbit-ask-folder-filter")
    }
}

/// The heading of one folder's chats: how many wait behind it when closed, a new chat there, and the folder's settings.
struct OrbitAskFolderHeader: View {
    // MARK: - Variables

    let ask: AskSessionStore
    let group: AskFolderGroup
    let isExpanded: Bool
    let onNewChat: (AskFolder) -> Void
    let onEdit: (AskFolder) -> Void
    #if os(macOS)
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false
    #endif

    /// What a closed group most needs the person for, or that one of its chats is at work.
    private var state: BrowserAskLifecycleState? {
        let states = group.chats.map(ask.effectiveLifecycleState(of:))
        return [.needsInput, .failed, .working, .waiting, .unreadDone].first(where: states.contains)
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 6) {
            if let folder = group.folder {
                OrbitAskFolderIcon(entry: ask.entry(of: folder), size: 13)
                Text(verbatim: ask.name(of: folder)).lineLimit(1).truncationMode(.middle)
            } else {
                Text("No Folder")
            }
            if !isExpanded {
                Text(group.chats.count, format: .number).monospacedDigit().foregroundStyle(.tertiary)
                if let state { OrbitAskStatusMark(state: state) }
            }
            Spacer(minLength: 4)
            Group {
                if let folder = group.folder {
                    Menu("Folder", systemImage: "ellipsis") { menu(folder) }.menuIndicator(.hidden).fixedSize()
                }
                Button("New Chat", systemImage: "square.and.pencil") { onNewChat(group.folder ?? AskFolder()) }
                    .help("New Chat in This Folder")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .tint(.secondary)
            #if os(macOS)
                // They come with the list's own arrow, which the pointer brings.
                .opacity(isHovered ? 1 : 0)
            #endif
        }
        #if os(macOS)
            .foregroundStyle(.secondary)
            .padding(.trailing, 16)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .animation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion), value: isHovered)
        #endif
        .contextMenu { if let folder = group.folder { menu(folder) } }
    }

    @ViewBuilder
    private func menu(_ folder: AskFolder) -> some View {
        Group {
            Button("New Chat", systemImage: "square.and.pencil") { onNewChat(folder) }
            Button("Folder Settings…", systemImage: "gearshape") { onEdit(folder) }
            #if os(macOS)
                if folder.hostID == nil, let path = folder.path {
                    Button("Reveal in Finder", systemImage: "arrow.up.forward.square") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
                    }
                }
            #endif
        }
        .labelStyle(.titleAndIcon)
    }
}

/// The groups of the list the person closed, by key. Kept on this device.
struct OrbitAskClosedFolders: DynamicProperty {
    @AppStorage("orbit.ask.closedFolders") private var stored = ""

    func isExpanded(_ key: String) -> Binding<Bool> {
        let closed = stored.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return Binding(
            get: { stored.isEmpty || !closed.contains("\(key).") },
            set: {
                stored = (closed.filter { $0 != "\(key)." && !$0.isEmpty } + ($0 ? [] : ["\(key)."])).joined(
                    separator: "\n")
            })
    }
}
