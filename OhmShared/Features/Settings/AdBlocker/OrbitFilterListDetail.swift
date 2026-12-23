import SwiftUI

/// What there is to know and to change about one filter list: what it does,
/// how current it is, where it comes from and its rules, and for one the
/// person added, what it is called and where it is listed.
struct OrbitFilterListDetail: View {
    // MARK: - Variables

    let core: OhmKernel
    let entry: OrbitFilterListEntry
    /// Called once the list is removed.
    var onRemove: () -> Void = {}

    @State private var details: FilterListDetails?
    @State private var name = ""
    @State private var summary = ""
    @State private var reach = FilterListReach.everywhere
    @State private var sites = ""
    @State private var showsRules = false
    @State private var asksToRemove = false

    // MARK: - Body

    var body: some View {
        content
            .task(id: entry) {
                details = try? core.query(GetFilterListDetails(id: entry.id))
                name = entry.title
                summary = entry.summary ?? ""
                reach = entry.scope.reach
                sites = entry.scope.sites.joined(separator: ", ")
            }
            .onDisappear {
                guard details != nil else { return }
                describe()
                applyScope()
            }
            .sheet(isPresented: $showsRules) {
                OrbitFilterListRules(core: core, entry: entry)
            }
    }

    #if os(macOS)
        private var content: some View {
            VStack(alignment: .leading, spacing: 12) {
                heading
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 5) { facts }
                Picker("Applies to:", selection: reached) { reaches }.fixedSize()
                if reach != .everywhere { sitesField }
                Toggle("Update automatically", isOn: updates).disabled(entry.added.map { $0.url == nil } ?? false)
                HStack {
                    Button(isText ? "Edit Rules…" : "Show Rules…") { showsRules = true }.disabled(details?.bytes == nil)
                    if entry.added != nil { removeButton("Remove…") }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        @ViewBuilder
        private var heading: some View {
            if let added = entry.added {
                TextField("Name", text: $name).font(.headline).onSubmit(describe)
                TextField("Description", text: $summary).onSubmit(describe)
                Picker("Category:", selection: group(of: added)) { groups }.fixedSize()
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: entry.title).font(.headline)
                    if let summary = entry.summary {
                        Text(verbatim: summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }

        private func fact(_ title: LocalizedStringResource, _ value: Text) -> some View {
            GridRow {
                Text("\(String(localized: title)):").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                value.textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            }
        }
    #else
        private var content: some View {
            Form {
                Section {
                    Toggle(isOn: Binding(get: { entry.isOn }, set: { entry.setOn($0, in: core) })) {
                        Text(verbatim: entry.title)
                    }
                } footer: {
                    if entry.added == nil, let summary = entry.summary { Text(verbatim: summary) }
                }
                if let added = entry.added {
                    Section {
                        TextField("Name", text: $name).onSubmit(describe)
                        TextField("Description", text: $summary).onSubmit(describe)
                        Picker("Category", selection: group(of: added)) { groups }
                    }
                }
                Section {
                    Picker("Applies To", selection: reached) { reaches }
                    if reach != .everywhere { sitesField }
                }
                Section { facts }
                Section {
                    if entry.added?.url != nil || entry.added == nil { Toggle("Update Automatically", isOn: updates) }
                    Button(isText ? "Edit Rules" : "Show Rules") { showsRules = true }.disabled(details?.bytes == nil)
                }
                if entry.added != nil {
                    Section { removeButton("Remove List") }
                }
            }
            .navigationTitle(entry.title)
            .navigationBarTitleDisplayMode(.inline)
        }

        private func fact(_ title: LocalizedStringResource, _ value: Text) -> some View {
            LabeledContent {
                value.lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            } label: {
                Text(title)
            }
        }
    #endif

    @ViewBuilder
    private var facts: some View {
        if let note = entry.note {
            fact(
                "Status",
                Text(note).foregroundStyle(entry.health.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)))
        }
        if let rules = details?.rules { fact("Rules", Text(rules, format: .number)) }
        if let updated = entry.updatedAt {
            fact("Updated", Text(updated.formatted(date: .abbreviated, time: .shortened)))
        }
        if let bytes = details?.bytes { fact("Size", Text(Int64(bytes), format: .byteCount(style: .file))) }
        if let version = details?.version { fact("Version", Text(verbatim: version)) }
        if let license = details?.license { fact("License", Self.linked(license)) }
        if let homepage = details?.homepage { fact("Website", Self.linked(homepage)) }
        if let address = details?.address { fact("Source", Self.linked(address)) }
    }

    /// `text` as a link when it is an address.
    private static func linked(_ text: String) -> Text {
        guard let url = URL(string: text), url.webScheme != nil else { return Text(verbatim: text) }
        var link = AttributedString(text)
        link.link = url
        return Text(link)
    }

    @ViewBuilder
    private var groups: some View {
        ForEach(FilterListGroup.all, id: \.self) { Text($0.title).tag($0) }
    }

    private func removeButton(_ title: LocalizedStringKey) -> some View {
        Button(title, role: .destructive) { asksToRemove = true }
            .confirmationDialog("Remove “\(entry.title)”?", isPresented: $asksToRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive, action: remove)
            }
    }

    @ViewBuilder
    private var reaches: some View {
        ForEach(FilterListReach.all, id: \.self) { Text($0.title).tag($0) }
    }

    private var sitesField: some View {
        TextField("Websites", text: $sites, prompt: Text(verbatim: "example.com, example.org"))
            .onSubmit(applyScope)
            .autocorrectionDisabled()
            #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
            #endif
    }

    private var reached: Binding<FilterListReach> {
        Binding(
            get: { reach },
            set: {
                reach = $0
                applyScope()
            })
    }

    private var isText: Bool { entry.added.map { $0.url == nil } ?? false }

    private var updates: Binding<Bool> {
        Binding(
            get: { entry.updatesItself && !isText },
            set: { _ = try? core.send(SetFilterListUpdates(id: entry.id, updatesItself: $0)) })
    }

    // MARK: - Actions

    private func group(of added: CustomFilterList) -> Binding<FilterListGroup> {
        Binding(get: { added.group }, set: { describe(in: $0) })
    }

    private func applyScope() {
        let sites = sites.split { $0 == "," || $0.isWhitespace }.map(String.init)
        _ = try? core.send(SetFilterListScope(id: entry.id, scope: FilterListScope(reach: reach, sites: sites)))
    }

    private func describe() { describe(in: entry.group) }

    private func describe(in group: FilterListGroup) {
        guard entry.added != nil else { return }
        // A name left as the list calls itself is no name of the person's.
        let name = name == entry.title ? entry.added?.name : name
        _ = try? core.send(DescribeCustomFilterList(id: entry.id, name: name, summary: summary, group: group))
    }

    private func remove() {
        details = nil
        _ = try? core.send(RemoveCustomFilterList(id: entry.id))
        onRemove()
    }
}

/// A list's rules: to read, or for one added as text, to edit.
private struct OrbitFilterListRules: View {
    let core: OhmKernel
    let entry: OrbitFilterListEntry

    @State private var text = ""
    @State private var isLoading = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let added = entry.added, added.url == nil {
                OrbitFilterRulesEditor(core: core, title: entry.title, text: text) { (text) throws(Rejection) in
                    _ = try core.send(SetFilterListText(id: entry.id, text: text))
                }
            } else {
                reader
            }
        }
        .id(isLoading)
        .task {
            let core = core
            let id = entry.id
            text = await Task.detached { (try? core.query(GetFilterListText(id: id))) ?? "" }.value
            isLoading = false
        }
    }

    #if os(macOS)
        private var reader: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: entry.title).font(.headline)
                OrbitFilterTextView(reading: text).orbitSettingsBorder()
                HStack {
                    if isLoading { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(OrbitSettingsMetrics.margin)
            .frame(width: 720, height: 520)
        }
    #else
        private var reader: some View {
            NavigationStack {
                OrbitFilterTextView(reading: text)
                    .overlay { if isLoading { ProgressView() } }
                    .navigationTitle(entry.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", systemImage: "checkmark") { dismiss() }
                        }
                    }
            }
        }
    #endif
}
