import SwiftUI

/// Makes a Space or edits one: its name and icon, and whether it shares another's sign-ins. Nothing changes until the
/// person saves.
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
    @State private var failure: String?

    private var isLocked: Bool { space.map(access.isLocked) ?? false }

    // MARK: - Initializers

    init(_ subject: Subject, browser: BrowserStore, access: BrowserSpaceAccessController) {
        self.browser = browser
        self.access = access
        var edited: SpaceModel?
        if case .edit(let id) = subject { edited = browser.spaceModel(id) }
        isNew = subject == .new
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
                Button(isNew ? "Create" : "Save") { save() }.disabled(isLocked)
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
        if let partner {
            Section {
                Toggle("Share website sign-ins with \(partner.settings.name)", isOn: $isShared)
            } footer: {
                Text("They also share history and the lock.")
            }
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

    // MARK: - Actions

    private func save() {
        do {
            try apply()
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }

    private func apply() throws {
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
    }
}
