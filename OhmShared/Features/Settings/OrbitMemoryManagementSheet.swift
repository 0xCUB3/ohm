import OhmCore
import OhmDeviceLink
import OhmMemory
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Types

extension MemoryCategory {
    fileprivate var title: String {
        switch self {
        case .profile: String(localized: "Profile")
        case .preference: String(localized: "Preferences")
        case .people: String(localized: "People")
        case .project: String(localized: "Projects")
        case .workflow: String(localized: "Workflows")
        case .decision: String(localized: "Decisions")
        }
    }
}

extension MemorySourceKind {
    fileprivate var title: String {
        switch self {
        case .chat: String(localized: "From a chat")
        case .activity: String(localized: "From activity")
        case .manual: String(localized: "Manual")
        case .external: String(localized: "External")
        case .imported: String(localized: "Imported")
        }
    }
}

private struct MemoryNoteFilter {
    var category: MemoryCategory?
    var source: MemorySourceKind?
    var scope: BrowserMemoryScope?
    var query = ""

    func includes(_ note: ManagedMemoryNote) -> Bool {
        !note.superseded && (category == nil || category == note.category)
            && (source == nil || source == note.source)
            && (scope == nil || (scope == .shared) == note.shared)
            && (query.isEmpty || note.body.localizedCaseInsensitiveContains(query))
    }
}

// MARK: - Manage Memory

struct OrbitMemoryManagementSheet<Review: View, Composer: View>: View {
    // MARK: - Variables

    let memory: MemorySessionStore
    let models: [ChatTitleModel]
    @Binding var linkedSpace: UUID?
    @ViewBuilder let review: Review
    @ViewBuilder let composer: Composer
    @Environment(\.dismiss) private var dismiss
    @State private var filter = MemoryNoteFilter()
    @State private var selected: ManagedMemoryNote?
    @State private var options = false
    @State private var forgotten: ForgottenMemory?
    @State private var external: [BrowserMemoryBlockRow] = []

    private var notes: [ManagedMemoryNote] { memory.managedNotes.filter(filter.includes) }
    private var folders: [BrowserMemoryBlockRow] {
        guard filter.category == nil, filter.scope != .space, filter.source == nil || filter.source == .external
        else { return [] }
        return external.filter {
            filter.query.isEmpty || $0.title.localizedCaseInsensitiveContains(filter.query)
                || $0.excerpt.localizedCaseInsensitiveContains(filter.query)
        }
    }

    // MARK: - Body

    var body: some View {
        Group {
            #if os(macOS)
                OrbitSettingsSheet(height: 520, closesOnReturn: false) {
                    HStack {
                        OrbitSettingsSearchField(text: $filter.query)
                        optionsButton
                    }
                    filters
                    listing.orbitSettingsBorder()
                    composer
                } actions: {
                    if let url = memory.summary?.vaultURL {
                        Button("Show in Finder") { OrbitSettingsPlatform.revealInFinder(url) }
                    }
                }
            #else
                NavigationStack {
                    VStack(spacing: 8) {
                        filters.padding(.horizontal)
                        listing
                        composer.padding(.horizontal)
                    }
                    .navigationTitle("Manage Memory")
                    .navigationBarTitleDisplayMode(.inline)
                    .searchable(text: $filter.query, placement: .navigationBarDrawer(displayMode: .always))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { optionsButton }
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    }
                }
            #endif
        }
        .sheet(item: $selected) { note in
            MemoryNoteEditor(memory: memory, note: note, forgotten: $forgotten)
        }
        .sheet(isPresented: $options) {
            MemoryOptionsSheet(memory: memory, models: models, filter: filter)
        }
        .onChange(of: memory.separateSpace) { _, separate in
            if separate == true, filter.scope == .shared { filter.scope = nil }
        }
        .onChange(of: memory.summary == nil) { _, invalid in
            if invalid {
                selected = nil
                options = false
                forgotten = nil
            }
        }
        .task(id: memory.revision) {
            guard !memory.access.isRemote, OhmLocalMemoryBackend.canUseExternalFolders,
                !ExternalMemoryPreferences.load().isEmpty
            else {
                external = []
                return
            }
            let rows = await memory.blocks(matching: "", scope: .shared)
            if !Task.isCancelled { external = rows.filter { $0.isExternal && !$0.isPendingApproval } }
        }
    }

    private var optionsButton: some View {
        Button("Options…") { options = true }.disabled(memory.summary == nil)
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let spaces = memory.summary?.spaces, !spaces.isEmpty {
                Picker("Mac Space", selection: Binding(get: { memory.access.spaceID }, set: { linkedSpace = $0 })) {
                    ForEach(spaces.keys.sorted { spaces[$0, default: ""] < spaces[$1, default: ""] }, id: \.self) {
                        Text(verbatim: spaces[$0, default: ""]).tag(Optional($0))
                    }
                }
            }
            HStack {
                Picker("Category", selection: $filter.category) {
                    Text("All Categories").tag(nil as MemoryCategory?)
                    ForEach(MemoryCategory.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
                Picker("Space", selection: $filter.scope) {
                    Text("All Spaces").tag(nil as BrowserMemoryScope?)
                    if memory.separateSpace == false { Text("Every Space").tag(Optional(BrowserMemoryScope.shared)) }
                    if memory.access.spaceID != nil { Text("This Space").tag(Optional(BrowserMemoryScope.space)) }
                }
                Picker("Source", selection: $filter.source) {
                    Text("All Sources").tag(nil as MemorySourceKind?)
                    ForEach(MemorySourceKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                }
            }.labelsHidden().pickerStyle(.menu).controlSize(.small)
        }
    }

    private var listing: some View {
        let matches = notes
        let readOnly = folders
        return List {
            if let failure = memory.failure { Text(failure).foregroundStyle(OhmStatusTone.danger.color) }
            if let forgotten {
                HStack {
                    Text("Note forgotten").foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") {
                        let access = memory.access
                        Task {
                            guard memory.access == access else { return }
                            await memory.bringBack(forgotten)
                            if memory.failure == nil {
                                self.forgotten = nil
                                memory.revision &+= 1
                            }
                        }
                    }.buttonStyle(.borderless)
                }
            }
            review
            ForEach(matches) { note in
                Button {
                    selected = note
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: note.body).lineLimit(3).multilineTextAlignment(.leading)
                        HStack {
                            Text(note.category.title).fontWeight(.medium)
                            Text(
                                "\(note.source.title) · \(note.updated.formatted(.dateTime.month(.abbreviated).day()))"
                            )
                            .foregroundStyle(.secondary)
                            Spacer()
                            if note.pinned { Image(systemName: "pin.fill").accessibilityLabel("Pinned") }
                            if note.locked { Image(systemName: "lock.fill").accessibilityLabel("Locked") }
                            if note.muted { Image(systemName: "speaker.slash").accessibilityLabel("Muted") }
                        }.font(.caption)
                    }.padding(.vertical, 4).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            ForEach(readOnly) { row in
                VStack(alignment: .leading) {
                    Label(row.title, systemImage: "folder")
                    Text(verbatim: row.excerpt).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                }.help(row.filePath)
            }
        }
        .overlay {
            if matches.isEmpty, readOnly.isEmpty, memory.summary?.proposals.isEmpty == true, forgotten == nil,
                memory.failure == nil
            {
                Text("No Memory Notes").foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Note editor

private struct MemoryNoteEditor: View {
    // MARK: - Variables

    let memory: MemorySessionStore
    let note: ManagedMemoryNote
    @Binding var forgotten: ForgottenMemory?
    @Environment(\.dismiss) private var dismiss
    @State private var bodyText: String
    @State private var category: MemoryCategory
    @State private var pinned: Bool
    @State private var locked: Bool
    @State private var muted: Bool
    @State private var shared: Bool
    @State private var saving = false
    @State private var failure: String?

    // MARK: - Initializers

    init(memory: MemorySessionStore, note: ManagedMemoryNote, forgotten: Binding<ForgottenMemory?>) {
        self.memory = memory
        self.note = note
        _forgotten = forgotten
        _bodyText = State(initialValue: note.body)
        _category = State(initialValue: note.category)
        _pinned = State(initialValue: note.pinned)
        _locked = State(initialValue: note.locked)
        _muted = State(initialValue: note.muted)
        _shared = State(initialValue: note.shared)
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Note", text: $bodyText, axis: .vertical).lineLimit(3...10)
                    Picker("Category", selection: $category) {
                        ForEach(MemoryCategory.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if memory.access.spaceID != nil, memory.separateSpace == false {
                        Picker("Space", selection: $shared) {
                            Text("Every Space").tag(true)
                            Text("This Space").tag(false)
                        }
                    }
                }
                Section {
                    Toggle("Pin", isOn: $pinned)
                    Toggle("Lock", isOn: $locked)
                    Toggle("Mute", isOn: $muted)
                } footer: {
                    Text("Locked notes can’t be replaced automatically. Muted notes stay out of replies.")
                }
                if !history.isEmpty {
                    Section("Previous Versions") {
                        ForEach(history) { prior in
                            VStack(alignment: .leading) {
                                Text(verbatim: prior.body)
                                Text(prior.updated, style: .date).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Button("Forget", role: .destructive) { commit(forget: true) }
                if let failure { Text(failure).foregroundStyle(OhmStatusTone.danger.color) }
            }
            .formStyle(.grouped).navigationTitle("Edit Memory")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { commit(forget: false) }
                        .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .disabled(saving)
        #if os(macOS)
            .frame(width: 480, height: 480)
        #endif
    }

    private var history: [ManagedMemoryNote] {
        var result: [ManagedMemoryNote] = []
        var id = note.replaces
        var seen = Set<String>()
        while let target = id, seen.insert(target).inserted,
            let prior = memory.managedNotes.first(where: { $0.superseded && $0.id == target })
        {
            result.append(prior)
            id = prior.replaces
        }
        return result
    }

    // MARK: - Mutators

    private func commit(forget: Bool) {
        let access = memory.access
        saving = true
        Task {
            defer { saving = false }
            guard memory.access == access else { return }
            if forget {
                forgotten = await memory.forget(blockID: note.id)
                if let error = memory.failure {
                    failure = error
                    return
                }
                memory.revision &+= 1
                dismiss()
                return
            }
            var edits: [MemoryManagementRequest.Action] = []
            if category != note.category || bodyText != note.body {
                edits.append(.edit(id: note.id, text: bodyText, category: category.rawValue))
            }
            if pinned != note.pinned { edits.append(.pin(id: note.id, enabled: pinned)) }
            if locked != note.locked { edits.append(.lock(id: note.id, enabled: locked)) }
            if muted != note.muted { edits.append(.mute(id: note.id, enabled: muted)) }
            if shared != note.shared { edits.append(.setScope(id: note.id, shared: shared)) }
            do {
                for edit in edits {
                    guard memory.access == access else { return }
                    try await memory.manage(edit)
                }
                dismiss()
            } catch {
                failure = String(localized: "Couldn’t save the note. Check its Space and try again.")
            }
        }
    }
}

// MARK: - Options

private struct MemoryOptionsSheet: View {
    // MARK: - Variables

    let memory: MemorySessionStore
    let models: [ChatTitleModel]
    let filter: MemoryNoteFilter
    @Environment(\.dismiss) private var dismiss
    @State private var options: MemoryLearningOptions?
    @State private var changes: [MemoryChangeEntry] = []
    @State private var candidates: [PastChatMemoryCandidate] = []
    @State private var selected = Set<Int>()
    @State private var reviewing = false
    @State private var busy = false
    @State private var failure: String?
    @State private var clearing: [ManagedMemoryNote] = []
    @State private var export: MemoryExport?
    @State private var exporting = false
    #if os(macOS)
        @State private var folders: [String] = []
        @State private var choosesFolder = false
    #endif

    private var matches: [ManagedMemoryNote] { memory.managedNotes.filter(filter.includes) }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Form {
                if let failure { Text(failure).foregroundStyle(OhmStatusTone.danger.color) }
                if let binding = Binding($options) {
                    learning(binding)
                    history
                    records
                    #if os(macOS)
                        if !memory.access.isRemote && OhmLocalMemoryBackend.canUseExternalFolders { externalFolders }
                    #endif
                } else if failure == nil {
                    ProgressView()
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Memory Options")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let options else { return }
                        run {
                            try await memory.manage(.configure(DeviceLinkCodec.encode(options)))
                            dismiss()
                        }
                    }.disabled(options == nil)
                }
            }
            .disabled(busy)
            .sheet(isPresented: $reviewing) { checklist }
            .fileExporter(isPresented: $exporting, document: export, contentType: .json, defaultFilename: "Ohm Memory")
            {
                if case .failure(let error) = $0 { failure = error.localizedDescription }
                export = nil
            }
            .confirmationDialog(
                "Forget the matching notes?",
                isPresented: Binding(
                    get: { !clearing.isEmpty }, set: { if !$0 { clearing = [] } }), titleVisibility: .visible,
                presenting: clearing
            ) { notes in
                Button("Forget \(notes.count) Notes", role: .destructive) {
                    run {
                        try await memory.clearNotes(notes)
                        dismiss()
                    }
                }
            }
        }
        .task {
            do {
                options = try await memory.learningOptions()
                changes = try await memory.recentChanges()
            } catch { failure = error.localizedDescription }
        }
        #if os(macOS)
            .frame(width: 500, height: 520)
        #endif
    }

    @ViewBuilder
    private func learning(_ prefs: Binding<MemoryLearningOptions>) -> some View {
        Section {
            Toggle("Learn from chats", isOn: prefs.chats)
            Toggle("Learn from Context Awareness", isOn: prefs.activity)
                .disabled(!prefs.wrappedValue.activityEnabled)
            if memory.access.spaceID != nil {
                Toggle("Keep Memory Separate in This Space", isOn: prefs.separate)
            }
        }
        Section("Categories") {
            ForEach(MemoryCategory.allCases, id: \.self) { category in
                Toggle(
                    category.title,
                    isOn: Binding(
                        get: { prefs.wrappedValue.categories.contains(category) },
                        set: { enabled in
                            if enabled {
                                prefs.wrappedValue.categories.insert(category)
                            } else {
                                prefs.wrappedValue.categories.remove(category)
                            }
                        }))
            }
        }
        Section {
            Picker("Distillation Model", selection: prefs.model) {
                Text("Automatic").tag(MemoryDistillationModel.automatic)
                Text("On This Mac").tag(MemoryDistillationModel.onDevice)
                ForEach(models) { model in
                    Text(verbatim: "\(model.providerTitle) · \(model.title)").tag(
                        MemoryDistillationModel.specific(model.id))
                }
                if case .specific(let id) = prefs.wrappedValue.model, !models.contains(where: { $0.id == id }) {
                    Text(verbatim: id).tag(MemoryDistillationModel.specific(id))
                }
                Text("Off").tag(MemoryDistillationModel.off)
            }
            Picker("Cadence", selection: prefs.cadence) {
                Text("When Chats Go Quiet").tag(MemoryLearningCadence.whenQuiet)
                Text("Once a Day").tag(MemoryLearningCadence.daily)
                Text("Only When I Ask").tag(MemoryLearningCadence.manualOnly)
            }.disabled(prefs.wrappedValue.model == .off)
            if !memory.access.isRemote {
                Button("Learn from Past Chats…") {
                    run {
                        candidates = try await memory.learnPastChats()
                        selected = []
                        reviewing = true
                    }
                }.disabled(
                    memory.onLearnPastChats == nil || !prefs.wrappedValue.chats || prefs.wrappedValue.model == .off)
            }
        }
    }

    private var checklist: some View {
        NavigationStack {
            List {
                if candidates.isEmpty { Text("No new notes to review.") }
                ForEach(candidates.indices, id: \.self) { index in
                    let fact = candidates[index].change
                    Toggle(
                        isOn: Binding(
                            get: { selected.contains(index) },
                            set: { include in
                                if include { selected.insert(index) } else { selected.remove(index) }
                            })
                    ) {
                        Text(verbatim: fact.text)
                        Text(fact.category.title)
                    }
                }
                if let failure { Text(failure).foregroundStyle(OhmStatusTone.danger.color) }
            }
            .navigationTitle("Learn from Past Chats")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { reviewing = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Selected") {
                        run {
                            try await memory.saveReviewed(selected.sorted().map { candidates[$0] })
                            reviewing = false
                            changes = try await memory.recentChanges()
                        }
                    }.disabled(selected.isEmpty)
                }
            }
        }.disabled(busy)
            #if os(macOS)
                .frame(width: 460, height: 400)
            #endif
    }

    private var history: some View {
        Section("Recent Changes") {
            if changes.isEmpty { Text("No Recent Changes").foregroundStyle(.secondary) }
            ForEach(changes) { entry in
                HStack {
                    VStack(alignment: .leading) {
                        if let note = memory.managedNotes.first(where: { $0.id == entry.noteID }) {
                            Text(verbatim: note.body).lineLimit(2)
                        }
                        Text(
                            "\(entry.kind.title) · \(entry.category.title) · \(entry.createdAt.formatted(.dateTime.month().day()))"
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Undo") {
                        run {
                            try await memory.manage(.undoChange(id: entry.id))
                            changes = try await memory.recentChanges()
                        }
                    }.buttonStyle(.borderless)
                }
            }
        }
    }

    private var records: some View {
        Section("Matching Notes (\(matches.count))") {
            Text(
                [
                    filter.category?.title ?? String(localized: "All Categories"),
                    filter.source?.title ?? String(localized: "All Sources"),
                    filter.scope.map {
                        $0 == .space ? String(localized: "This Space") : String(localized: "Every Space")
                    }
                        ?? String(localized: "All Spaces"),
                    filter.query,
                ].filter { !$0.isEmpty }.joined(separator: " · ")
            )
            .font(.caption).foregroundStyle(.secondary)
            Button("Export…") {
                export = MemoryExport(notes: matches)
                exporting = true
            }
            Button("Clear…", role: .destructive) { clearing = matches }
        }.disabled(matches.isEmpty)
    }

    #if os(macOS)
        private var externalFolders: some View {
            Section("Notes Folders") {
                ForEach(folders, id: \.self) { folder in
                    HStack {
                        Label(URL(fileURLWithPath: folder).lastPathComponent, systemImage: "folder").help(folder)
                        Spacer()
                        Button("Remove") { saveFolders(folders.filter { $0 != folder }) }.buttonStyle(.borderless)
                    }
                }
                Button("Add Notes Folder…") { choosesFolder = true }
            }
            .onAppear { folders = ExternalMemoryPreferences.load() }
            .fileImporter(isPresented: $choosesFolder, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { saveFolders(folders + [url.path]) }
            }
        }

        private func saveFolders(_ paths: [String]) {
            ExternalMemoryPreferences.save(paths)
            folders = ExternalMemoryPreferences.load()
            memory.revision &+= 1
        }
    #endif

    // MARK: - Mutators

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        let access = memory.access
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            guard memory.access == access else { return }
            do { try await action() } catch {
                failure = String(localized: "Couldn’t complete the change. Check the notes and try again.")
            }
        }
    }
}

extension MemoryChangeEntry.Kind {
    fileprivate var title: String {
        switch self {
        case .add: String(localized: "Added")
        case .replace: String(localized: "Replaced")
        case .confirm: String(localized: "Confirmed")
        case .pendingReview: String(localized: "Pending Review")
        }
    }
}

private struct MemoryExport: FileDocument {
    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.json]
    let notes: [ManagedMemoryNote]

    init(notes: [ManagedMemoryNote]) { self.notes = notes }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(notes))
    }
}
