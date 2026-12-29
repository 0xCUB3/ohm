import SwiftUI

/// Every filter list by category, the catalog's and the person's own, each
/// with its switch and what there is to know about it, as Safari shows its
/// extensions.
struct OrbitFilterListsView: View {
    // MARK: - Variables

    let core: OhmKernel

    @State private var search = ""
    @State private var addsList = false
    @State private var editsFilters = false
    #if os(macOS)
        @State private var selection: UUID?
        /// A list just added, which the list scrolls to.
        @State private var shown: UUID?
        @Environment(\.dismiss) private var dismiss
    #else
        /// A list just added, whose page opens.
        @State private var added: UUID?
    #endif

    private var groups: [(group: FilterListGroup, lists: [OrbitFilterListEntry])] {
        OrbitFilterListEntry.grouped(core.state.filterLists, matching: search)
    }

    // MARK: - Body

    #if os(macOS)
        var body: some View {
            let groups = groups
            let selected = groups.lazy.flatMap(\.lists).first { $0.id == selection }
            VStack(alignment: .leading, spacing: OrbitSettingsMetrics.listSpacing) {
                HStack(alignment: .top, spacing: OrbitSettingsMetrics.listSpacing) {
                    VStack(spacing: 8) {
                        OrbitSettingsSearchField(text: $search)
                        ScrollViewReader { reader in
                            List(selection: $selection) {
                                ForEach(groups, id: \.group) { group in
                                    Section {
                                        ForEach(group.lists) { row($0).listRowSeparator(.hidden) }
                                    } header: {
                                        Text(group.group.title)
                                    }
                                    .listSectionSeparator(.hidden)
                                }
                            }
                            .listStyle(.bordered)
                            .onChange(of: shown) { _, added in
                                guard let added else { return }
                                reader.scrollTo(added, anchor: .center)
                                shown = nil
                            }
                        }
                        .orbitSettingsList(empty: groups.isEmpty ? "No Lists" : nil)
                    }
                    .frame(width: 290)
                    ScrollView {
                        if let selected {
                            OrbitFilterListDetail(core: core, entry: selected) { selection = nil }.id(selected.id)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .orbitSettingsList(empty: selected == nil ? "No Selection" : nil)
                }
                HStack {
                    Button("Add List…") { addsList = true }
                    Button("My Filters…") { editsFilters = true }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(OrbitSettingsMetrics.margin)
            .frame(width: 740, height: 540)
            .onAppear { selection = selection ?? groups.first?.lists.first?.id }
            .sheet(isPresented: $editsFilters) { myFilters }
            .sheet(isPresented: $addsList) {
                OrbitFilterListAdder(core: core) { added in
                    search = ""
                    selection = added
                    shown = added
                }
            }
        }

        private func row(_ entry: OrbitFilterListEntry) -> some View {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(get: { entry.isOn }, set: { entry.setOn($0, in: core) })) {
                    Text(verbatim: entry.title)
                }
                .labelsHidden()
                Text(verbatim: entry.title).lineLimit(1).truncationMode(.middle).help(entry.title)
                Spacer(minLength: 0)
                if let note = entry.note, entry.health.isFailure {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(OhmStatusTone.warning.color)
                        .help(Text(note))
                        .accessibilityLabel(Text(note))
                }
            }
        }
    #else
        var body: some View {
            let groups = groups
            List {
                if search.isEmpty {
                    Section { Button("My Filters") { editsFilters = true } }
                }
                ForEach(groups, id: \.group) { group in
                    Section {
                        ForEach(group.lists) { row($0) }
                    } header: {
                        Text(group.group.title)
                    }
                }
            }
            .overlay { if groups.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search)
            .navigationTitle("Filter Lists")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add List", systemImage: "plus") { addsList = true }
                }
            }
            .sheet(isPresented: $addsList) {
                OrbitFilterListAdder(core: core) { added = $0 }
            }
            .sheet(isPresented: $editsFilters) { myFilters }
            .navigationDestination(item: $added) { OrbitFilterListRow(core: core, id: $0) }
        }

        private func row(_ entry: OrbitFilterListEntry) -> some View {
            NavigationLink {
                OrbitFilterListRow(core: core, id: entry.id)
            } label: {
                LabeledContent {
                    Text(entry.isOn ? "On" : "Off")
                } label: {
                    Text(verbatim: entry.title)
                    if let note = entry.note {
                        Text(note).foregroundStyle(
                            entry.health.isFailure
                                ? AnyShapeStyle(OhmStatusTone.danger.color) : AnyShapeStyle(.secondary))
                    }
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button(entry.isOn ? "Turn Off" : "Turn On", systemImage: entry.isOn ? "xmark" : "checkmark") {
                    entry.setOn(!entry.isOn, in: core)
                }
                .tint(entry.isOn ? .gray : OhmStatusTone.success.color)
            }
        }
    #endif

    private var myFilters: some View {
        OrbitFilterRulesEditor(
            core: core, title: String(localized: "My Filters"), text: core.state.filterLists.customFilters
        ) { (text) throws(Rejection) in
            _ = try core.send(SetCustomFilters(text: text))
        }
    }
}

#if os(iOS)
    /// A list's page, which follows the list and goes with it.
    private struct OrbitFilterListRow: View {
        let core: OhmKernel
        let id: UUID

        @Environment(\.dismiss) private var dismiss

        var body: some View {
            let lists = core.state.filterLists
            if let entry = lists.lists.first(where: { $0.id == id }).map(OrbitFilterListEntry.init)
                ?? lists.customLists.first(where: { $0.list.id == id }).map(OrbitFilterListEntry.init)
            {
                OrbitFilterListDetail(core: core, entry: entry) { dismiss() }
            }
        }
    }
#endif
