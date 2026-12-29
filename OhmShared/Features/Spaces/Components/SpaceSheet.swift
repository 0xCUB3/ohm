import SwiftUI

/// Erases what the engines keep for a Space no window has shown, which has no pages to let go of first.
@MainActor
final class UnshownSpaceDataDeleter: BrowserSpaceDataDeleting {
    // MARK: - Variables

    private let browser: BrowserStore

    // MARK: - Initializers

    init(browser: BrowserStore) {
        self.browser = browser
    }

    // MARK: - Actions - Deletion

    func deleteData(for deletion: SpaceDeletionState) async throws {
        let ephemeral = browser.isPrivateBrowsing || BrowserLaunchEnvironment.current.usesEphemeralProfileStorage
        for profileID in deletion.erasing {
            let erased = await browser.core.deleteData(
                DeleteProfileData(requestID: UUID(), profileID: profileID, ephemeral: ephemeral))
            guard erased else { throw BrowserSpaceDeletionError.dataNotErased }
        }
    }
}

/// Makes a Space or edits one: its name, icon and color, and whether it shares another's sign-ins. Nothing changes until
/// the person saves.
struct SpaceSheet: View {
    // MARK: - Types

    enum Subject: Hashable, Identifiable {
        case new
        case edit(UUID)

        var id: Self { self }
    }

    // MARK: - Variables

    let browser: BrowserStore
    let access: BrowserSpaceAccessController
    /// The Space to edit, or nil to make one.
    private let space: SpaceModel?
    private let isNew: Bool
    /// The Space whose sign-ins this one may share: the shown one for a new Space, and a Sub-Space's own primary.
    private let partner: SpaceModel?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ohmAccent) private var ohmAccent
    @State private var name: String
    @State private var symbol: String
    @State private var accent: SpaceAccent
    @State private var isShared: Bool
    @State private var asksToSeparate = false
    @State private var isSaving = false
    @State private var failure: String?
    @FocusState private var isNaming: Bool

    private var isLocked: Bool { space.map(access.isLocked) ?? false }
    private var isGone: Bool { space.map { browser.isDeleting($0.id) } ?? !isNew }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !isSaving && !isLocked && !trimmedName.isEmpty }

    // MARK: - Initializers

    init(_ subject: Subject, browser: BrowserStore, access: BrowserSpaceAccessController) {
        self.browser = browser
        self.access = access
        var edited: SpaceModel?
        if case .edit(let id) = subject { edited = browser.spaceModel(id) }
        space = edited
        isNew = subject == .new
        if let edited {
            let primary = browser.primary(of: edited)
            partner = primary === edited ? nil : primary
        } else {
            partner = browser.isPrivateBrowsing ? nil : browser.shownSpace.flatMap { access.isLocked($0) ? nil : $0 }
        }
        _name = State(initialValue: edited?.settings.name ?? "")
        _symbol = State(initialValue: edited?.settings.symbol ?? "square.grid.2x2")
        _accent = State(initialValue: edited?.settings.accent ?? Self.leastWorn(in: browser))
        _isShared = State(initialValue: partner != nil)
    }

    // MARK: - Body

    var body: some View {
        content
            .confirmationDialog(
                separation?.title ?? "", isPresented: $asksToSeparate, titleVisibility: .visible,
                presenting: separation
            ) { asked in
                Button(asked.confirm) { commit() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(verbatim: $0.message)
            }
            // What was typed or read here is the Space's: it goes when the Space locks.
            .onChange(of: isLocked) { if isLocked { dismiss() } }
            .onChange(of: isGone, initial: true) { if isGone { dismiss() } }
    }

    private var content: some View {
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
            if let space, isLocked {
                OrbitSettingsLockedSpaceSection(
                    space: space, spaceAccess: access,
                    description: "Unlock \(space.settings.name) to change its settings.")
            } else {
                fields
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Create" : "Save", action: save).disabled(!canSave)
            }
        }
    }

    @ViewBuilder
    private var fields: some View {
        Section {
            TextField("Name", text: $name, prompt: Text("Space Name"))
                .focused($isNaming)
                // Once it is on screen, or the icons after it, which take the arrow keys, would have the focus.
                .task { isNaming = true }
                #if os(macOS)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                #else
                    .submitLabel(.done)
                    .onSubmit(save)
                #endif
            OrbitSymbolGrid(selection: $symbol, fill: accent.color(with: ohmAccent))
            VStack(alignment: .leading, spacing: 10) {
                // The swatches are named already.
                Text("Color").accessibilityHidden(true)
                SpaceAccentPicker(selection: $accent)
            }
        } footer: {
            if let failure { Text(verbatim: failure).foregroundStyle(OhmStatusTone.danger.color) }
        }
        if let partner {
            Section {
                Toggle("Share website sign-ins with \(partner.settings.name)", isOn: $isShared)
            } footer: {
                Text("They also share history and the lock.")
            }
        }
    }

    // MARK: - Actions - Saving

    /// What separating the Sub-Space asks first, in the core's words, or nil while it keeps sharing.
    private var separation: (title: String, message: String, confirm: String)? {
        guard let space, let partner, !isShared, browser.primary(of: space) !== space else { return nil }
        let name = space.settings.name
        guard
            let title = try? SpaceQuestionLabel.separateTitle.localizedText(
                first: name, second: partner.settings.name),
            let message = try? SpaceQuestionLabel.separateMessage.localizedText(argument: name),
            let confirm = try? SpaceQuestionLabel.separateConfirm.localizedPlainText()
        else { return nil }
        return (title, message, confirm)
    }

    private func save() {
        guard canSave else { return }
        isNaming = false
        if separation == nil { commit() } else { asksToSeparate = true }
    }

    private func commit() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                if let space { try change(space) } else { try await make() }
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    /// Makes the Space whole or not at all: one whose name or icon the core refuses goes again before anyone sees it, so
    /// the person can correct the sheet, sharing included, and try once more. A deletion that can't finish keeps its
    /// record, which the next cleanup resumes, and the refusal is still what the person reads.
    private func make() async throws {
        let id = UUID()
        do {
            try browser.addSpace(id, sharingWith: isShared ? partner?.id : nil, shows: false)
            if let made = browser.spaceModel(id) { try identify(made) }
        } catch {
            if browser.spaceModel(id) != nil {
                try? await browser.deleteSpace(id, dataDeleter: UnshownSpaceDataDeleter(browser: browser))
            }
            throw error
        }
        browser.selectSpace(id)
    }

    /// Its name comes first, so that a refusal there leaves the Space sharing as it did.
    private func change(_ space: SpaceModel) throws {
        try identify(space)
        guard separation != nil else { return }
        try browser.family.commit(
            SeparateSpace(workspaceID: browser.family.workspaceID, spaceID: space.id), from: browser)
    }

    private func identify(_ space: SpaceModel) throws {
        let settings = space.settings
        let chosenSymbol = symbol.isEmpty ? settings.symbol : symbol
        guard trimmedName != settings.name || chosenSymbol != settings.symbol || accent != settings.accent else {
            return
        }
        if let rejection = browser.updateSpaceIdentity(
            space.id, name: trimmedName, symbol: chosenSymbol, accent: accent)
        {
            throw rejection
        }
    }

    /// The first color the fewest Spaces wear, which a new one starts with.
    private static func leastWorn(in browser: BrowserStore) -> SpaceAccent {
        let worn = browser.availableSpaces.map(\.settings.accent)
        if worn.isEmpty { return .system }
        return SpaceAccent.pickerOrder.min { first, second in
            worn.count { $0 == first } < worn.count { $0 == second }
        } ?? .system
    }
}
