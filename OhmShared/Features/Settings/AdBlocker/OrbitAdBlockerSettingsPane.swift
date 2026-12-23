import SwiftUI
import UniformTypeIdentifiers

/// The Ad Blocker's settings. Simple is whether it is on, what it blocks and
/// hides, and updating. Advanced is what's behind that: every list, the
/// person's own filters, the sites it is paused on and a backup. Both show the
/// same choices, so nothing depends on which one is open.
struct OrbitAdBlockerSettingsPane: View {
    // MARK: - Types

    private enum Page: CaseIterable {
        case simple, advanced

        var title: LocalizedStringKey { self == .simple ? "Simple" : "Advanced" }
    }

    /// Where an update the person asked for has come to.
    private enum Update {
        case idle, running, offline
    }

    #if os(macOS)
        private enum Sheet: Identifiable {
            case lists, filters, pausedSites

            var id: Self { self }
        }
    #endif

    // MARK: - Variables

    let browser: BrowserStore
    let core: OhmKernel
    let spaceAccess: BrowserSpaceAccessController
    let filterListUpdater: BrowserFilterListUpdater?

    @State private var page = Page.simple
    @State private var update = Update.idle
    @State private var newExceptionDomain = ""
    @State private var exceptionError: String?
    @State private var choosesBackup = false
    @State private var backup: OrbitFilterFile?
    @State private var backupFailure: String?
    #if os(macOS)
        @State private var sheet: Sheet?
    #else
        @State private var editsFilters = false
    #endif

    private var pausedSites: [SiteContentBlocking] { Self.pausedSites(of: browser, access: spaceAccess) }

    private var blockingSites: [SiteContentBlocking] {
        var seen = Set<SiteOrigin>()
        return
            pausedSites
            .filter { seen.insert($0.origin).inserted }
            .sorted {
                $0.origin.displayName.localizedCaseInsensitiveCompare($1.origin.displayName) == .orderedAscending
            }
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { core.state.filterLists.isOn },
            set: { _ = try? core.send(SetContentBlocking(isOn: $0)) })
    }

    private var schedule: Binding<FilterUpdateSchedule> {
        Binding(
            get: { core.state.filterLists.schedule },
            set: { _ = try? core.send(SetFilterSchedule(schedule: $0)) })
    }

    /// The lists that are on, the catalog's and the person's own.
    private func active(_ lists: FilterLists) -> [OrbitFilterListEntry] {
        (lists.lists.map(OrbitFilterListEntry.init) + lists.customLists.map(OrbitFilterListEntry.init)).filter(\.isOn)
    }

    /// When the lists last updated, or what keeps some of them from it.
    private func status(_ lists: [OrbitFilterListEntry]) -> (text: String, isFailure: Bool) {
        let failing = lists.count { $0.health.isFailure }
        if update == .offline { return (String(localized: "You’re not connected to the internet."), true) }
        if failing == 1 { return (String(localized: "1 list couldn’t update."), true) }
        if failing > 0 { return (String(localized: "\(failing) lists couldn’t update."), true) }
        guard let updated = lists.compactMap(\.updatedAt).max() else {
            return (String(localized: "Not updated yet."), false)
        }
        return (String(localized: "Updated \(updated.formatted(date: .abbreviated, time: .shortened))."), false)
    }

    // MARK: - Body

    var body: some View {
        let lists = core.state.filterLists
        content(lists, active: active(lists))
            .fileImporter(isPresented: $choosesBackup, allowedContentTypes: [.json, .data]) { result in
                do {
                    try importBackup(from: result.get())
                    backupFailure = nil
                } catch {
                    backupFailure = (error as? Rejection)?.explanation ?? error.localizedDescription
                }
            }
            .orbitFilterFileExporter($backup)
    }

    #if os(macOS)
        private func content(_ lists: FilterLists, active: [OrbitFilterListEntry]) -> some View {
            VStack(spacing: 0) {
                pages.fixedSize().padding(.top, 16)
                switch page {
                case .simple: simple(lists, active: active)
                case .advanced: advanced(lists, active: active)
                }
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .lists: OrbitFilterListsView(core: core)
                case .filters: myFilters
                case .pausedSites: pausedSitesSheet
                }
            }
        }

        private func simple(_ lists: FilterLists, active: [OrbitFilterListEntry]) -> some View {
            OrbitSettingsForm {
                OrbitSettingsRow("Ad Blocker") {
                    Toggle("Enable Ad Blocker", isOn: isOn)
                }
                OrbitSettingsRow("Block") { switches(for: lists.kinds.filter { $0.kind.group != .annoyances }) }
                    .disabled(!lists.isOn)
                    .orbitSettingsGroup()
                OrbitSettingsRow("Hide") {
                    let kinds = lists.kinds.filter { $0.kind.group == .annoyances }
                    let half = (kinds.count + 1) / 2
                    HStack(alignment: .top, spacing: 24) {
                        switches(for: Array(kinds.prefix(half)))
                        switches(for: Array(kinds.dropFirst(half)))
                    }
                }
                .disabled(!lists.isOn)
                .orbitSettingsGroup()
                if lists.isCustomized {
                    Button("Restore Defaults", action: restoreDefaults)
                }
                OrbitSettingsRow("Filters") {
                    HStack {
                        Button("Update Now") { Task { await updateNow() } }.disabled(update == .running || !lists.isOn)
                        if update == .running { ProgressView().controlSize(.small) }
                    }
                }
                .orbitSettingsGroup()
                let status = status(active)
                OrbitSettingsCaption(Text(verbatim: status.text), isError: status.isFailure)
            }
        }

        private func advanced(_ lists: FilterLists, active: [OrbitFilterListEntry]) -> some View {
            OrbitSettingsForm {
                OrbitSettingsRow("Filter lists") {
                    HStack {
                        Button("Edit Filter Lists…") { sheet = .lists }
                        Text("\(active.count) on").foregroundStyle(.secondary)
                    }
                }
                OrbitSettingsPopUp("Update lists", selection: schedule) { schedules }
                OrbitSettingsRow("My filters") {
                    Button("Edit My Filters…") { sheet = .filters }
                }
                .orbitSettingsGroup()
                OrbitSettingsRow("Paused sites") {
                    Button("Manage Paused Sites…") { sheet = .pausedSites }
                }
                OrbitSettingsRow("Backup") {
                    HStack {
                        Button("Export…", action: exportBackup)
                        Button("Import…") { choosesBackup = true }
                    }
                }
                .orbitSettingsGroup()
                OrbitSettingsCaption(failure: backupFailure)
            }
        }

        private func switches(for kinds: [FilterKindState]) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(kinds, id: \.kind) { state in
                    Toggle(isOn: binding(for: state)) {
                        Text(state.kind.title)
                            + (state.isCustomized ? Text(" (Custom)").foregroundStyle(.secondary) : Text(verbatim: ""))
                    }
                }
            }
        }

        private var pausedSitesSheet: some View {
            OrbitSettingsSheet {
                HStack {
                    TextField("Website", text: $newExceptionDomain, prompt: Text(verbatim: "example.com"))
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .onSubmit(addException)
                    Button("Pause Blocking", action: addException)
                        .disabled(newExceptionDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                OrbitSettingsCaption(failure: exceptionError)
                List(blockingSites, id: \.origin) { site in
                    HStack {
                        Text(verbatim: site.origin.displayName)
                        Spacer()
                        Button("Enable Blocking") { resumeBlocking(site) }.buttonStyle(.link)
                    }
                }
                .orbitSettingsList(empty: blockingSites.isEmpty ? "No Paused Sites" : nil)
            }
        }
    #else
        private func content(_ lists: FilterLists, active: [OrbitFilterListEntry]) -> some View {
            Form {
                Section { pages.listRowBackground(Color.clear).listRowInsets(EdgeInsets()) }
                switch page {
                case .simple: simple(lists, active: active)
                case .advanced: advanced(active: active)
                }
            }
            .formStyle(.grouped)
            .sheet(isPresented: $editsFilters) { myFilters }
        }

        @ViewBuilder
        private func simple(_ lists: FilterLists, active: [OrbitFilterListEntry]) -> some View {
            Section { Toggle("Ad Blocker", isOn: isOn) }
            Section("Block") { switches(for: lists.kinds.filter { $0.kind.group != .annoyances }) }
                .disabled(!lists.isOn)
            Section("Hide") { switches(for: lists.kinds.filter { $0.kind.group == .annoyances }) }
                .disabled(!lists.isOn)
            if lists.isCustomized {
                Section { Button("Restore Defaults", action: restoreDefaults) }
            }
            let status = status(active)
            Section {
                Button {
                    Task { await updateNow() }
                } label: {
                    HStack {
                        Text("Update Now")
                        Spacer()
                        if update == .running { ProgressView() }
                    }
                }
                .disabled(update == .running || !lists.isOn)
            } footer: {
                Text(verbatim: status.text).foregroundStyle(
                    status.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
        }

        @ViewBuilder
        private func advanced(active: [OrbitFilterListEntry]) -> some View {
            Section {
                NavigationLink {
                    OrbitFilterListsView(core: core)
                } label: {
                    LabeledContent("Filter Lists") { Text("\(active.count) On") }
                }
                Picker("Update Lists", selection: schedule) { schedules }
            }
            Section {
                Button("Edit My Filters") { editsFilters = true }
                NavigationLink {
                    pausedSitesPage
                } label: {
                    LabeledContent("Paused Sites") { Text(blockingSites.count, format: .number) }
                }
            }
            Section {
                Button("Export Backup…", action: exportBackup)
                Button("Import Backup…") { choosesBackup = true }
            } footer: {
                if let backupFailure { Text(verbatim: backupFailure).foregroundStyle(.red) }
            }
        }

        private func switches(for kinds: [FilterKindState]) -> some View {
            ForEach(kinds, id: \.kind) { state in
                Toggle(isOn: binding(for: state)) {
                    Text(state.kind.title)
                    if state.isCustomized { Text("Custom") }
                }
            }
        }

        private var pausedSitesPage: some View {
            Form {
                Section {
                    HStack(spacing: 8) {
                        TextField("example.com", text: $newExceptionDomain)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .onSubmit(addException)
                        Button("Pause", action: addException)
                            .disabled(newExceptionDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } footer: {
                    if let exceptionError { Text(exceptionError).foregroundStyle(.red) }
                }
                Section {
                    ForEach(blockingSites, id: \.origin) { Text($0.origin.displayName) }
                        .onDelete { $0.map { blockingSites[$0] }.forEach(resumeBlocking) }
                }
            }
            .navigationTitle("Paused Sites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if !blockingSites.isEmpty { EditButton() } }
        }
    #endif

    private var pages: some View {
        Picker("Ad Blocker Settings", selection: $page) {
            ForEach(Page.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var schedules: some View {
        ForEach(FilterUpdateSchedule.all, id: \.self) { Text($0.title).tag($0) }
    }

    private var myFilters: some View {
        OrbitFilterRulesEditor(
            core: core, title: String(localized: "My Filters"), text: core.state.filterLists.customFilters
        ) { (text) throws(Rejection) in
            _ = try core.send(SetCustomFilters(text: text))
        }
    }

    private func binding(for state: FilterKindState) -> Binding<Bool> {
        Binding(
            get: { state.isOn },
            set: { _ = try? core.send(SetFilterKind(kind: state.kind, isOn: $0)) })
    }

    // MARK: - Actions - Paused Sites

    /// Every site paused in a Space that isn't locked. A locked one keeps to
    /// itself which sites it has been to.
    static func pausedSites(
        of browser: BrowserStore, access: BrowserSpaceAccessController
    ) -> [SiteContentBlocking] {
        browser.core.state.blockingSites.filter { site in
            browser.spaceModel(site.spaceID).map { !access.isLocked($0) } ?? false
        }
    }

    // MARK: - Actions - Exceptions and Updates

    private func addException() {
        guard
            let space = browser.spaceModel(browser.selectedSpaceID) ?? browser.spaceModels.first
        else {
            exceptionError = String(localized: "No active Space available.")
            return
        }
        guard !spaceAccess.isLocked(space) else {
            exceptionError = String(localized: "Unlock \(space.settings.name) before adding site exceptions.")
            return
        }
        guard let origin = SiteOrigin(domainInput: newExceptionDomain) else {
            if !newExceptionDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                exceptionError = String(localized: "Enter a valid domain such as example.com.")
            }
            return
        }
        do {
            try core.send(SetSiteContentBlocking(spaceID: space.id, origin: origin, blocks: false))
            newExceptionDomain = ""
            exceptionError = nil
        } catch {
            exceptionError = error.localizedDescription
        }
    }

    private func resumeBlocking(_ site: SiteContentBlocking) {
        for paused in pausedSites where paused.origin == site.origin {
            _ = try? core.send(SetSiteContentBlocking(spaceID: paused.spaceID, origin: paused.origin, blocks: true))
        }
    }

    private func restoreDefaults() {
        _ = try? core.send(ResetFilterLists())
    }

    private func updateNow() async {
        guard let filterListUpdater, filterListUpdater.isOnline else {
            update = .offline
            return
        }
        update = .running
        _ = try? core.send(RefreshFilterLists())
        await filterListUpdater.check()
        update = .idle
    }

    // MARK: - Actions - Backup

    private func exportBackup() {
        guard let text = try? core.query(ExportFilterBackup()) else { return }
        backup = OrbitFilterFile(text: text, type: .json, name: String(localized: "Ohm Ad Blocker"))
    }

    private func importBackup(from file: URL) throws {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        guard let space = browser.spaceModel(browser.selectedSpaceID) ?? browser.spaceModels.first else { return }
        let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        _ = try core.send(ImportFilterBackup(spaceID: space.id, text: text))
    }
}
