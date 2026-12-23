import OhmCore
import SwiftUI

#if os(macOS)
    import OhmAgentRuntime
#endif

/// Makes a Space or edits one: its name and icon, whether it shares another's sign-ins, what its chats are told, and on
/// a Mac the folder they work in. Nothing changes until the person saves.
struct SpaceSheet: View {
    // MARK: - Types

    enum Subject: Hashable, Identifiable {
        case new
        case edit(UUID)

        var id: Self { self }
    }

    // MARK: - Static Variables

    private static let symbols = [
        "house", "briefcase", "book", "graduationcap", "airplane", "cart", "hammer", "heart", "leaf", "music.note",
        "gamecontroller", "star",
    ]
    #if os(macOS)
        private static let symbolHeight: CGFloat = 28
    #else
        private static let symbolHeight: CGFloat = 44
    #endif
    private static let maximumInstructions = CapacityLimits.current.spaceInstructions

    // MARK: - Variables

    let browser: BrowserStore
    let access: BrowserSpaceAccessController
    /// The Space to edit, or the one this sheet made when saving stopped halfway.
    @State private var space: SpaceModel?
    private let isNew: Bool
    /// The Space whose sign-ins this one may share: the shown one for a new Space, and a Sub-Space's own primary.
    private let partner: SpaceModel?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var symbol: String
    @State private var isShared: Bool
    @State private var instructions: String
    /// The instructions as they were when the sheet opened: only what the person changed is written, so another device's
    /// newer words stay.
    @State private var openedInstructions: String
    @State private var folder: SpaceFolder?
    @State private var failure: String?
    @State private var isSaving = false

    private var isLocked: Bool { space.map(access.isLocked) ?? false }
    private var excess: Int { instructions.utf16.count - Self.maximumInstructions }

    // MARK: - Initializers

    init(_ subject: Subject, browser: BrowserStore, access: BrowserSpaceAccessController) {
        self.browser = browser
        self.access = access
        var edited: SpaceModel?
        if case .edit(let id) = subject { edited = browser.spaceModel(id) }
        isNew = subject == .new
        let isReadable = edited.map { !access.isLocked($0) } ?? false
        if let edited {
            let primary = browser.primary(of: edited)
            partner = primary === edited ? nil : primary
        } else {
            partner = browser.isPrivateBrowsing ? nil : browser.shownSpace.flatMap { access.isLocked($0) ? nil : $0 }
        }
        _space = State(initialValue: edited)
        _name = State(initialValue: edited?.settings.name ?? "")
        _symbol = State(initialValue: edited?.settings.symbol ?? "")
        _isShared = State(initialValue: partner != nil)
        let instructions = isReadable ? edited?.settings.instructions ?? "" : ""
        _instructions = State(initialValue: instructions)
        _openedInstructions = State(initialValue: instructions)
        _folder = State(initialValue: isReadable ? BrowserSpaceFolders.shared[edited?.id] : nil)
    }

    // MARK: - Body

    var body: some View {
        #if os(macOS)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.headline).padding([.top, .horizontal], 20)
                form
            }
            .frame(width: 460)
            .fixedSize(horizontal: false, vertical: true)
        #else
            NavigationStack { form.navigationTitle(title).navigationBarTitleDisplayMode(.inline) }
        #endif
    }

    private var title: LocalizedStringKey { isNew ? "New Space" : "Edit Space" }

    private var form: some View {
        Form {
            if !isLocked { fields }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Create" : "Save") { save() }.disabled(isLocked || isSaving || excess > 0)
            }
        }
        // What was typed or read here is the Space's: it goes when the Space locks.
        .onChange(of: isLocked) { dismiss() }
    }

    @ViewBuilder
    private var fields: some View {
        Section {
            TextField("Name", text: $name, prompt: Text("Space Name"))
            symbolGrid
        } footer: {
            if let failure { Text(verbatim: failure).foregroundStyle(.red) }
        }
        if !browser.isPrivateBrowsing {
            if let partner {
                Section {
                    Toggle("Share website sign-ins with \(partner.settings.name)", isOn: $isShared)
                } footer: {
                    Text("They also share history and the lock.")
                }
            }
            Section {
                TextField(
                    "Instructions", text: $instructions, prompt: Text("What every chat in this Space should know"),
                    axis: .vertical
                )
                .lineLimit(4...10)
                .labelsHidden()
                .accessibilityIdentifier("space-instructions")
            } header: {
                Text("Instructions")
            } footer: {
                if excess > 0 {
                    Text("\(excess) characters over the limit").foregroundStyle(.red)
                } else {
                    #if os(iOS)
                        Text("Choose this Space’s folder and note on your Mac.")
                    #endif
                }
            }
            #if os(macOS)
                folderSection
            #endif
        }
    }

    // MARK: - Subviews

    /// Every icon at once, the chosen one marked, as Safari shows a profile's.
    private var symbolGrid: some View {
        let isKnown = symbol.isEmpty || Self.symbols.contains(symbol)
        #if os(macOS)
            let count = Self.symbols.count
        #else
            let count = Self.symbols.count / 2
        #endif
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: count), spacing: 6) {
            ForEach(isKnown ? Self.symbols : [symbol] + Self.symbols.dropLast(), id: \.self) { name in
                let isChosen = name == symbol
                Button {
                    symbol = name
                } label: {
                    Image(systemName: name)
                        .frame(maxWidth: .infinity, minHeight: Self.symbolHeight)
                        .foregroundStyle(isChosen ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                        .background(
                            isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.quaternary),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: name))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Icon")
    }

    #if os(macOS)
        private var folderSection: some View {
            Section {
                LabeledContent("Folder") {
                    if let folder {
                        Text(verbatim: folder.name).help(folder.path)
                        Button("Remove", systemImage: "xmark.circle.fill") { self.folder = nil }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                    Button("Choose Folder…", action: chooseFolder)
                }
                if let folder, folder.isThere {
                    let notes = folder.notes()
                    Picker("Note", selection: Binding(get: { folder.note }, set: { self.folder?.note = $0 })) {
                        Text("None").tag(String?.none)
                        ForEach(notes, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
                        if !notes.contains(SpaceFolder.newNote) {
                            Divider()
                            Text("Create “\(SpaceFolder.newNote)”").tag(Optional(SpaceFolder.newNote))
                        }
                    }
                }
            } footer: {
                if let folder, !folder.isThere {
                    Text("“\(folder.name)” isn’t there anymore.").foregroundStyle(.red)
                } else {
                    Text("New chats start in the folder and keep the note current. Both stay on this Mac.")
                }
            }
        }
    #endif

    // MARK: - Actions

    #if os(macOS)
        private func chooseFolder() {
            OrbitAskComposerView.pickLocalFolder(startingAt: folder?.path) { path in
                var chosen = SpaceFolder(path: path, note: folder?.note)
                if chosen.noteURL == nil { chosen.note = nil }
                // The only note there is the one to keep.
                let notes = chosen.notes()
                if chosen.note == nil, notes.count == 1 { chosen.note = notes[0] }
                folder = chosen
            }
        }
    #endif

    private func save() {
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await apply()
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func apply() async throws {
        let kept = try await keptFolder()
        if space == nil {
            let id = UUID()
            try browser.addSpace(id, sharingWith: isShared ? partner?.id : nil)
            space = browser.spaceModel(id)
        } else if !isNew, partner != nil, !isShared, let id = space?.id {
            try browser.family.commit(
                SeparateSpace(workspaceID: browser.family.workspaceID, spaceID: id), from: browser)
        }
        guard let space else { return }
        let (settings, typed) = (space.settings, name.trimmingCharacters(in: .whitespacesAndNewlines))
        let (newName, newSymbol) = (
            typed.isEmpty ? settings.name : typed, symbol.isEmpty ? settings.symbol : symbol
        )
        if newName != settings.name || newSymbol != settings.symbol,
            let rejection = browser.updateSpaceIdentity(
                space.id, name: newName, symbol: newSymbol, accent: settings.accent)
        {
            throw rejection
        }
        guard !browser.isPrivateBrowsing else { return }
        if instructions != openedInstructions { try browser.setInstructions(instructions, in: space.id) }
        BrowserSpaceFolders.shared[space.id] = kept
    }

    /// The folder as it is kept: one agents may work in, since the person picked it, with the note it was to have made.
    private func keptFolder() async throws -> SpaceFolder? {
        #if os(macOS)
            guard var kept = folder, kept.isThere else { return folder }
            guard let path = await OhmWorkspaceService().approveUserSelectedFolder(kept.path) else {
                throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: kept.path])
            }
            kept = SpaceFolder(path: path, note: kept.note)
            let title = name.isEmpty ? kept.name : name
            return kept.note == SpaceFolder.newNote && kept.noteURL == nil ? try kept.makingNote(titled: title) : kept
        #else
            return folder
        #endif
    }
}
