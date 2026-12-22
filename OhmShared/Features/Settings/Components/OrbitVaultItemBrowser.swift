import OhmCore
import SwiftUI

#if os(macOS)
    /// The saved logins and passkeys beside what is known about the selected one, as Safari's Extensions
    /// settings lay out. The rows are plain text, so a list of thousands scrolls and searches at once.
    struct OrbitVaultItemBrowser<ExportButton: View, Footer: View>: View {
        // MARK: - Variables

        /// The Space's items, or nil until they are read.
        let items: [VaultListItem]?
        let policy: (UUID) -> Binding<VaultAgentPolicy?>
        let defaultPolicy: VaultAgentPolicy
        @ViewBuilder let exportSelection: (Set<UUID>) -> ExportButton
        @ViewBuilder let footer: Footer

        @State private var query = ""
        @State private var selection: Set<UUID> = []

        private var selected: [VaultListItem] { (items ?? []).filter { selection.contains($0.id) } }

        var body: some View {
            OrbitSettingsListDetail(height: 300) {
                list
            } detail: {
                detail
            } footer: {
                OrbitSettingsSearchField(text: $query)
                    .frame(width: OrbitSettingsMetrics.listWidth)
                    .accessibilityLabel("Search passwords")
                Spacer()
                footer
            }
        }

        // MARK: - Actions - Layout

        private var list: some View {
            let matches = VaultListItem.matches(for: query, in: items ?? [])
            return List(matches, selection: $selection) { OrbitVaultItemRow(item: $0) }
                .overlay {
                    if items == nil {
                        ProgressView().controlSize(.small)
                    } else if matches.isEmpty {
                        Text(query.isEmpty ? "No Passwords" : "No Results").foregroundStyle(.tertiary)
                    }
                }
        }

        @ViewBuilder
        private var detail: some View {
            let selected = selected
            if let item = selected.first, selected.count == 1 {
                ScrollView {
                    Form { OrbitVaultItemDetail(item: item, policy: policy(item.id), defaultPolicy: defaultPolicy) }
                        .formStyle(.columns)
                        .padding(OrbitSettingsMetrics.margin)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else if selected.count > 1 {
                VStack(spacing: OrbitSettingsMetrics.listSpacing) {
                    Text("\(selected.count) Selected").foregroundStyle(.secondary)
                    exportSelection(Set(selected.map(\.id)))
                }
            } else {
                Text("No Selection").font(.title3).foregroundStyle(.tertiary)
            }
        }
    }
#else
    /// The saved logins and passkeys in a grouped form. One row opens at a time to show what is known
    /// about it and what agents may do with it.
    struct OrbitVaultItemSection: View {
        // MARK: - Variables

        /// The Space's items, or nil until they are read.
        let items: [VaultListItem]?
        let policy: (UUID) -> Binding<VaultAgentPolicy?>
        let defaultPolicy: VaultAgentPolicy

        @State private var query = ""
        @State private var openID: UUID?

        var body: some View {
            let matches = VaultListItem.matches(for: query, in: items ?? [])
            Section("Passwords") {
                if let items, !items.isEmpty {
                    TextField("Search", text: $query)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if matches.isEmpty { Text("No Results").foregroundStyle(.secondary) }
                    ForEach(matches) { item in
                        DisclosureGroup(
                            isExpanded: Binding(
                                get: { openID == item.id }, set: { openID = $0 ? item.id : nil })
                        ) {
                            if openID == item.id {
                                OrbitVaultItemDetail(
                                    item: item, policy: policy(item.id), defaultPolicy: defaultPolicy)
                            }
                        } label: {
                            OrbitVaultItemRow(item: item)
                        }
                    }
                } else if items == nil {
                    ProgressView()
                } else {
                    Text("No Passwords").foregroundStyle(.secondary)
                }
            }
        }
    }
#endif

private struct OrbitVaultItemRow: View {
    let item: VaultListItem

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: item.title).lineLimit(1)
                if !item.username.isEmpty {
                    Text(verbatim: item.username)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        } icon: {
            Image(systemName: item.symbol).foregroundStyle(Color.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What a login or passkey says about itself without its secrets, and what agents may do with it.
private struct OrbitVaultItemDetail: View {
    let item: VaultListItem
    @Binding var policy: VaultAgentPolicy?
    let defaultPolicy: VaultAgentPolicy

    init(item: VaultListItem, policy: Binding<VaultAgentPolicy?>, defaultPolicy: VaultAgentPolicy) {
        self.item = item
        _policy = policy
        self.defaultPolicy = defaultPolicy
    }

    var body: some View {
        #if os(macOS)
            Text(verbatim: item.title).font(.headline).lineLimit(2)
        #endif
        if !item.username.isEmpty {
            row("User name") { Text(verbatim: item.username).textSelection(.enabled) }
        }
        row("Websites") {
            VStack(alignment: .leading) {
                ForEach(item.sites, id: \.self) { Text(verbatim: $0).lineLimit(1).truncationMode(.middle) }
            }
        }
        if item.hasCode { row("Verification code") { Text("Saved") } }
        if item.hasNotes { row("Notes") { Text("Saved") } }
        row(item.isPasskey ? "Created" : "Password changed") {
            Text(item.changedAt, format: .dateTime.year().month().day())
        }
        #if os(macOS)
            OrbitSettingsPopUp("Agent access", selection: $policy, width: 200) { policyChoices }
        #else
            Picker("Agent access", selection: $policy) { policyChoices }
        #endif
    }

    // MARK: - Actions - Rows

    @ViewBuilder
    private var policyChoices: some View {
        Text("Default (\(defaultPolicy.title))").tag(VaultAgentPolicy?.none)
        Divider()
        ForEach(VaultAgentPolicy.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
    }

    private func row(_ title: LocalizedStringResource, @ViewBuilder content: () -> some View) -> some View {
        #if os(macOS)
            OrbitSettingsRow(title, content: content)
        #else
            LabeledContent {
                content()
            } label: {
                Text(title)
            }
        #endif
    }
}
