import SwiftUI

/// Native customization sheet for the iPad toolbar: a list in edit mode with
/// "In the Toolbar" (reorder, remove) and "More" (add), applying changes
/// immediately. Extension rows drive the shared `InstalledExtension.pinned`
/// state so Mac and iPad stay on one source of truth.
struct OrbitIPadToolbarSheet: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel
    let arrangement: OrbitIPadToolbarArrangement
    let dismiss: () -> Void

    private var space: SpaceModel? {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked ? nil : model.browser.shownSpace
    }

    private var extensions: BrowserExtensions? {
        model.browser.core.engines.browserExtensions
    }

    private var enabledExtensions: [InstalledExtension] {
        guard let space, let extensions else { return [] }
        return extensions.installed(in: space).filter(\.enabled)
    }

    private var pinnedExtensionIDs: [String] {
        enabledExtensions.filter(\.pinned).map(\.id)
    }

    private var unpinnedExtensions: [InstalledExtension] {
        enabledExtensions.filter { !$0.pinned }
    }

    private var activeItems: [String] {
        arrangement.toolbarItems(pinnedExtensionIDs: pinnedExtensionIDs)
    }

    private var hasMoreItems: Bool {
        !arrangement.moreBuiltInItems().isEmpty || !unpinnedExtensions.isEmpty
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            List {
                Section("In the Toolbar") {
                    ForEach(activeItems, id: \.self) { id in
                        rowContent(for: id)
                    }
                    .onMove(perform: moveItems)
                    .onDelete(perform: removeItems)
                }

                if hasMoreItems {
                    Section("More") {
                        ForEach(arrangement.moreBuiltInItems()) { item in
                            addRow(
                                title: item.title,
                                symbol: item.symbol,
                                icon: nil
                            ) {
                                arrangement.add(item)
                            }
                        }
                        ForEach(unpinnedExtensions) { item in
                            addRow(
                                title: item.name,
                                symbol: "puzzlepiece.extension",
                                icon: extensions?.icon(of: item)
                            ) {
                                pin(item, true)
                            }
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Customize Toolbar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset", action: reset)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", action: dismiss)
                }
            }
            .task(id: space?.id) {
                guard let space, let extensions else { return }
                extensions.list(space)
                for item in extensions.installed(in: space) where item.enabled {
                    await extensions.loadIcon(of: item, in: space)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private func rowContent(for id: String) -> some View {
        if let builtIn = OrbitIPadToolbarArrangement.builtIn(for: id) {
            itemLabel(title: builtIn.title, symbol: builtIn.symbol, icon: nil)
        } else if let extID = OrbitIPadToolbarArrangement.extensionID(of: id),
            let item = enabledExtensions.first(where: { $0.id == extID })
        {
            itemLabel(title: item.name, symbol: "puzzlepiece.extension", icon: extensions?.icon(of: item))
        }
    }

    private func addRow(
        title: String,
        symbol: String,
        icon: UIImage?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "plus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                itemLabel(title: title, symbol: symbol, icon: icon)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .deleteDisabled(true)
        .moveDisabled(true)
    }

    private func itemLabel(title: String, symbol: String, icon: UIImage?) -> some View {
        HStack(spacing: 12) {
            if let icon {
                Image(uiImage: icon)
                    .renderingMode(.original)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 24, height: 24)
                    .clipShape(.rect(cornerRadius: 5))
            } else {
                Image(systemName: symbol)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .frame(width: 24, height: 24)
            }
            Text(verbatim: title)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    // MARK: - Actions - Editing

    private func moveItems(from source: IndexSet, to destination: Int) {
        var next = activeItems
        next.move(fromOffsets: source, toOffset: destination)
        let visibleExtensionIDs = Set(enabledExtensions.map(\.id))
        arrangement.keep(next, visibleExtensionIDs: visibleExtensionIDs)
    }

    private func removeItems(at offsets: IndexSet) {
        let current = activeItems
        for index in offsets {
            let id = current[index]
            if let builtIn = OrbitIPadToolbarArrangement.builtIn(for: id) {
                arrangement.remove(builtIn)
            } else if let extID = OrbitIPadToolbarArrangement.extensionID(of: id),
                let item = enabledExtensions.first(where: { $0.id == extID })
            {
                pin(item, false)
            }
        }
    }

    private func pin(_ item: InstalledExtension, _ pinned: Bool) {
        guard let space, let extensions else { return }
        extensions.change(item, pinned ? .pin : .unpin, in: space)
    }

    private func reset() {
        arrangement.reset()
        for item in unpinnedExtensions {
            pin(item, true)
        }
    }
}
