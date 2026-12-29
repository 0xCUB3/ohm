import SwiftUI

/// The items of a category, with what sorts them and adds one over the list.
struct OrbitPasswordsList: View {
    // MARK: - Variables

    @Bindable var model: OrbitPasswordsModel

    @AppStorage("orbit.passwords.order") private var orderID = OrbitPasswordOrder.title.id
    @AppStorage("orbit.passwords.isReversed") private var isReversed = false
    #if os(macOS)
        @FocusState private var isListFocused: Bool
    #endif

    var body: some View {
        let listed = model.listed(in: .named(orderID), reversed: isReversed)
        #if os(macOS)
            let categoryCount = model.query.isEmpty ? listed.count : model.count(of: model.category)
        #endif
        list(of: listed)
            .overlay { if listed.isEmpty { placeholder } }
            .navigationTitle(Text(model.category.title))
            #if os(macOS)
                .navigationSubtitle("\(categoryCount) Items")
                .safeAreaInset(edge: .top, spacing: 0) {
                    OrbitSettingsSearchField(
                        text: $model.query,
                        onMoveDown: {
                            guard let first = listed.first else { return }
                            model.selection = [first.id]
                            isListFocused = true
                        }
                    )
                    .accessibilityLabel("Search passwords")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            #else
                .searchable(text: $model.query, prompt: "Search")
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem { orderMenu }
                ToolbarItem {
                    Button("New Password", systemImage: "plus") { model.draft = .new() }
                        .keyboardShortcut("n")
                        .help("New Password")
                }
            }
    }

    // MARK: - Actions - Layout

    #if os(macOS)
        private func list(of items: [VaultListItem]) -> some View {
            List(items, selection: $model.selection) { row($0) }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .onDeleteCommand { model.deleting = model.selected }
                .focused($isListFocused)
        }
    #else
        private func list(of items: [VaultListItem]) -> some View {
            List(
                items,
                selection: Binding(
                    get: { model.selection.first }, set: { model.selection = Set([$0].compactMap { $0 }) })
            ) { item in
                row(item)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { model.deleting = [item] }
                    }
                    .modifier(OrbitPasswordCopySwipe { copyAction(for: item) })
            }
            .listStyle(.plain)
        }

        /// Copies the code among codes, and for an account that has no password.
        @ViewBuilder
        private func copyAction(for item: VaultListItem) -> some View {
            if item.hasCode, model.category == .codes || !item.hasPassword {
                Button("Copy Code", systemImage: "lock.badge.clock") { model.copyCode(of: item) }
            } else if item.hasPassword {
                Button("Copy Password", systemImage: "key") { model.copyPassword(of: item) }
            }
        }
    #endif

    private func row(_ item: VaultListItem) -> some View {
        OrbitPasswordRow(item: item)
            // The lines start under the titles, and none lies over the first row.
            .alignmentGuide(.listRowSeparatorLeading) { _ in OrbitPasswordRow.titleInset }
            #if os(macOS)
                .listRowSeparator(.visible, edges: .bottom)
            #else
                .listRowSeparator(.hidden, edges: .top)
            #endif
            .contextMenu { OrbitPasswordItemMenu(model: model, item: item) }
    }

    @ViewBuilder
    private var placeholder: some View {
        if model.items == nil {
            ProgressView().controlSize(.small)
        } else if !model.query.isEmpty {
            ContentUnavailableView.search(text: model.query)
        } else {
            ContentUnavailableView("No Items", systemImage: model.category.symbol)
        }
    }

    private var orderMenu: some View {
        Menu("Sort", systemImage: "arrow.up.arrow.down") {
            Group {
                Picker("Sort By", selection: $orderID) {
                    ForEach(OrbitPasswordOrder.offered) { order in
                        Label {
                            Text(order.title)
                        } icon: {
                            Image(systemName: order.symbol)
                        }
                        .tag(order.id)
                    }
                }
                .pickerStyle(.inline)
                Picker("Order", selection: $isReversed) {
                    Label("Forward", systemImage: "arrow.up").tag(false)
                    Label("Reverse", systemImage: "arrow.down").tag(true)
                }
                .pickerStyle(.inline)
            }
            .labelStyle(.titleAndIcon)
        }
        .help("Sort")
    }
}

/// An item as the list shows it. A symbol marks one without a password, since one account can have a password too.
private struct OrbitPasswordRow: View {
    // MARK: - Static Variables

    private nonisolated static let iconSize: CGFloat = 32
    private nonisolated static let spacing: CGFloat = 12
    nonisolated static let titleInset = iconSize + spacing

    // MARK: - Variables

    let item: VaultListItem

    var body: some View {
        HStack(spacing: Self.spacing) {
            OrbitSiteIcon(name: item.title, sites: item.sites, size: Self.iconSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title).lineLimit(1)
                if !item.account.isEmpty {
                    Text(verbatim: item.account).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if item.isPasskey {
                Image(systemName: OrbitPasswordCategory.passkeys.symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Passkey")
            } else if item.provider != nil {
                Image(systemName: AutofillMark.provider.symbol)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        #if os(macOS)
            .padding(.vertical, 6)
        #endif
        .accessibilityElement(children: .combine)
    }
}

/// What can be done with an item where it is listed.
private struct OrbitPasswordItemMenu: View {
    // MARK: - Variables

    let model: OrbitPasswordsModel
    let item: VaultListItem

    var body: some View {
        Group {
            if !item.username.isEmpty {
                Button("Copy User Name", systemImage: "person") {
                    OrbitSettingsPlatform.copyToPasteboard(item.username)
                }
            }
            if item.hasPassword {
                Button("Copy Password", systemImage: "key") { model.copyPassword(of: item) }
            }
            if item.hasCode {
                Button("Copy Verification Code", systemImage: "lock.badge.clock") { model.copyCode(of: item) }
            }
            Divider()
            #if os(macOS)
                if let site = item.sites.first, let url = URL(string: site.description) {
                    Button("Open Website", systemImage: "safari") { OrbitSettingsPlatform.openInOhm(url) }
                }
            #endif
            if item.hasPassword {
                Button("Edit…", systemImage: "pencil") { Task { await model.edit(item) } }
            }
            Button("Delete…", systemImage: "trash", role: .destructive) {
                model.deleting = model.selection.contains(item.id) ? model.selected : [item]
            }
        }
        .labelStyle(.titleAndIcon)
    }
}

#if !os(macOS)
    /// Copies from a row with a swipe, in the accent the person chose.
    private struct OrbitPasswordCopySwipe<Actions: View>: ViewModifier {
        // MARK: - Variables

        @ViewBuilder let actions: () -> Actions
        @Environment(\.ohmAccent) private var ohmAccent

        // MARK: - Body

        func body(content: Content) -> some View {
            content.swipeActions(edge: .leading) { actions().tint(ohmAccent) }
        }
    }
#endif
