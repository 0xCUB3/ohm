import SwiftUI

struct OrbitAdBlockerSettingsPane: View {
    // MARK: - Types

    private struct CustomFilterListNote {
        let text: LocalizedStringResource
        let isError: Bool
    }

    // MARK: - Variables

    let browser: BrowserStore
    let core: OhmKernel
    let spaceAccess: BrowserSpaceAccessController
    let filterListUpdater: BrowserFilterListUpdater?

    @State private var isUpdatingLists = false
    @State private var updateStatus: String?
    @State private var updateFailed = false
    @State private var customListError: String?
    @State private var newExceptionDomain = ""
    @State private var exceptionError: String?
    #if os(macOS)
        @State private var showsCustomLists = false
        @State private var showsPausedSites = false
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

    private func filterListSummary(for lists: FilterLists) -> String {
        let activeCount = lists.lists.filter(\.isOn).count + lists.customLists.filter(\.list.isOn).count
        let failingCount =
            lists.lists.filter { $0.isOn && $0.isFailing }.count
            + lists.customLists.filter { $0.list.isOn && $0.isFailing }.count
        let countLabel =
            activeCount == 1
            ? String(localized: "1 list active")
            : String(localized: "\(activeCount) lists active")
        if failingCount > 0 {
            let failureLabel =
                failingCount == 1
                ? String(localized: "1 failed")
                : String(localized: "\(failingCount) failed")
            return "\(countLabel) · \(failureLabel)"
        }
        return countLabel
    }

    private func customFilterListNote(for entry: CustomFilterListState) -> CustomFilterListNote? {
        guard entry.list.isOn else { return nil }
        if entry.isTooLarge {
            return CustomFilterListNote(text: SettingsLabel.filterListTooLarge.text, isError: true)
        }
        if entry.isFailing {
            return CustomFilterListNote(text: SettingsLabel.filterListUpdateFailed.text, isError: true)
        }
        if entry.updatedAt == nil {
            return CustomFilterListNote(text: "Not updated yet", isError: false)
        }
        return nil
    }

    private var level: Binding<ContentBlockingLevel> {
        Binding(
            get: { core.state.filterLists.level },
            set: { _ = try? core.send(SetContentBlockingLevel(level: $0)) })
    }

    private var lastUpdated: Date? {
        let lists = core.state.filterLists
        return (lists.lists.compactMap(\.updatedAt) + lists.customLists.compactMap(\.updatedAt)).max()
    }

    #if os(macOS)
        var body: some View {
            let lists = core.state.filterLists
            OrbitSettingsForm {
                OrbitSettingsPopUp("Protection level", selection: level) {
                    ForEach(ContentBlockingLevel.all, id: \.self) { Text($0.title).tag($0) }
                }
                OrbitSettingsCaption(Text(lists.level.summary))

                OrbitSettingsRow("Filter lists") {
                    HStack {
                        Button("Update Filter Lists") { Task { await updateFilterLists() } }
                            .disabled(isUpdatingLists)
                        if isUpdatingLists { ProgressView().controlSize(.small) }
                    }
                }
                .orbitSettingsGroup()
                OrbitSettingsCaption(Text(verbatim: listsCaption(for: lists)), isError: updateFailed)
                Button("Manage Custom Lists…") { showsCustomLists = true }
                    .disabled(!lists.level.blocksContent)

                OrbitSettingsRow("Paused sites") {
                    Button("Manage Paused Sites…") { showsPausedSites = true }
                }
                .orbitSettingsGroup()
            }
            .sheet(isPresented: $showsCustomLists) { customListsSheet(lists) }
            .sheet(isPresented: $showsPausedSites) { pausedSitesSheet }
        }

        /// How many lists are on and when they last updated, or what the last update ran into.
        private func listsCaption(for lists: FilterLists) -> String {
            if updateFailed, let updateStatus { return updateStatus }
            let summary = filterListSummary(for: lists)
            guard let lastUpdated else { return summary }
            return String(
                localized: "\(summary). Updated \(lastUpdated.formatted(date: .abbreviated, time: .shortened)).")
        }

        private func customListsSheet(_ lists: FilterLists) -> some View {
            OrbitSettingsSheet {
                OrbitFilterListAdder(core: core, error: $customListError)
                OrbitSettingsCaption(failure: customListError)
                List(lists.customLists, id: \.list.id) { entry in
                    HStack {
                        Toggle(
                            isOn: Binding(
                                get: { entry.list.isOn },
                                set: { setCustomFilterList(entry.list.id, isOn: $0) }
                            )
                        ) {
                            Text(verbatim: entry.title).lineLimit(1)
                            if let note = customFilterListNote(for: entry) {
                                Text(note.text).foregroundStyle(note.isError ? Color.red : Color.secondary)
                            }
                        }
                        .help(entry.list.url ?? "")
                        Spacer()
                        removeButton(
                            String(format: String(localized: SettingsLabel.removeFilterList.text), entry.title)
                        ) { removeCustomFilterList(entry.list.id) }
                    }
                }
                .orbitSettingsList(empty: lists.customLists.isEmpty ? "No Custom Lists" : nil)
            }
        }

        private var pausedSitesSheet: some View {
            OrbitSettingsSheet {
                addressField(
                    Text("Website"), prompt: "example.com", text: $newExceptionDomain, add: "Pause Blocking",
                    action: addException)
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

        private func addressField(
            _ label: Text, prompt: String, text: Binding<String>, add: LocalizedStringResource,
            action: @escaping () -> Void
        ) -> some View {
            HStack {
                TextField(text: text, prompt: Text(verbatim: prompt)) { label }
                    .labelsHidden()
                    .autocorrectionDisabled()
                    .onSubmit(action)
                Button(action: action) { Text(add) }
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }

        private func removeButton(_ title: String, action: @escaping () -> Void) -> some View {
            Button(title, systemImage: "minus.circle", action: action)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help(title)
        }
    #else
        var body: some View {
            let lists = core.state.filterLists
            Form {
                Section {
                    Picker("Protection Level", selection: level) {
                        ForEach(ContentBlockingLevel.all, id: \.self) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)

                    LabeledContent("Filter Lists", value: filterListSummary(for: lists))

                    if let lastUpdated {
                        LabeledContent(
                            "Last Updated",
                            value: lastUpdated.formatted(date: .abbreviated, time: .shortened)
                        )
                    }

                    HStack {
                        Button {
                            Task { await updateFilterLists() }
                        } label: {
                            if isUpdatingLists {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Updating Filter Lists…")
                                }
                            } else {
                                Text("Update Filter Lists")
                            }
                        }
                        .disabled(isUpdatingLists)

                        Spacer()

                        if let updateStatus {
                            Text(updateStatus)
                                .font(.caption)
                                .foregroundStyle(updateFailed ? Color.red : Color.secondary)
                        }
                    }
                } header: {
                    Text("Content Blocking")
                } footer: {
                    Text(lists.level.summary)
                }

                Section {
                    ForEach(lists.customLists, id: \.list.id) { entry in
                        let removeLabel = String(
                            format: String(localized: SettingsLabel.removeFilterList.text),
                            entry.title
                        )
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .lineLimit(1)
                                if let url = entry.list.url {
                                    Text(verbatim: url)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(url)
                                }
                                if let note = customFilterListNote(for: entry) {
                                    Text(note.text)
                                        .font(.caption)
                                        .foregroundStyle(note.isError ? Color.red : Color.secondary)
                                }
                            }
                            Spacer()
                            Toggle(
                                entry.title,
                                isOn: Binding(
                                    get: { entry.list.isOn },
                                    set: { setCustomFilterList(entry.list.id, isOn: $0) }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            Button {
                                removeCustomFilterList(entry.list.id)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(removeLabel)
                            .accessibilityLabel(removeLabel)
                        }
                    }

                    OrbitFilterListAdder(core: core, error: $customListError)

                    if let customListError {
                        Text(customListError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    if let title = SettingsSection.customFilterLists.title {
                        Text(title)
                    }
                } footer: {
                    Text(SettingsFootnote.customFilterListsSubscribe.text)
                }
                .disabled(!lists.level.blocksContent)

                Section("Paused Sites") {
                    HStack(spacing: 8) {
                        TextField("example.com", text: $newExceptionDomain)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .onSubmit(addException)
                        Button("Add Exception", action: addException)
                            .disabled(newExceptionDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if let exceptionError {
                        Text(exceptionError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if blockingSites.isEmpty {
                        Text("No site exceptions")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(blockingSites, id: \.origin) { site in
                            HStack {
                                Text(site.origin.displayName)
                                Spacer()
                                Button("Enable Blocking", systemImage: "shield") {
                                    resumeBlocking(site)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
    #endif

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

    // MARK: - Actions - Custom Filter Lists

    private func setCustomFilterList(_ id: UUID, isOn: Bool) {
        do {
            _ = try core.send(SetCustomFilterList(id: id, isOn: isOn))
            customListError = nil
        } catch {
            customListError = error.explanation
        }
    }

    private func removeCustomFilterList(_ id: UUID) {
        do {
            _ = try core.send(RemoveCustomFilterList(id: id))
            customListError = nil
        } catch {
            customListError = error.explanation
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

    private func updateFilterLists() async {
        isUpdatingLists = true
        updateFailed = false
        defer { isUpdatingLists = false }
        do {
            try core.send(RefreshFilterLists())
        } catch {
            updateFailed = true
            updateStatus = error.localizedDescription
            return
        }
        guard let filterListUpdater else {
            updateFailed = true
            updateStatus = String(localized: "Filter list updater unavailable")
            return
        }
        await filterListUpdater.check()
        let updatedLists = core.state.filterLists
        let failingCount =
            updatedLists.lists.filter { $0.isOn && $0.isFailing }.count
            + updatedLists.customLists.filter { $0.list.isOn && $0.isFailing }.count
        if failingCount > 0 {
            updateFailed = true
            updateStatus =
                failingCount == 1
                ? String(localized: "1 list failed to update")
                : String(localized: "\(failingCount) lists failed to update")
        } else {
            updateFailed = false
            updateStatus = String(localized: "Up to date")
        }
    }
}
