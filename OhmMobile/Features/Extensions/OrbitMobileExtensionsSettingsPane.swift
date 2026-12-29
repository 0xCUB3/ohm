import SwiftUI

/// The Extensions pane in iOS and iPadOS Settings, following Safari's list-and-detail
/// layout: installed extensions with their status, a toggle, website access,
/// extension settings and removal.
struct OrbitMobileExtensionsSettingsPane: View {
    // MARK: - Variables

    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    var onDismiss: (() -> Void)? = nil

    @State private var selectedSpaceID: UUID?

    private var space: SpaceModel? {
        browser.spaceModel(selectedSpaceID ?? browser.selectedSpaceID) ?? browser.spaceModels.first
    }

    // MARK: - Body

    var body: some View {
        if let extensions = browser.core.engines.browserExtensions, let space {
            Form {
                OrbitSettingsSpacePickerSection(spaces: browser.spaceModels, selection: $selectedSpaceID)
                if spaceAccess.isLocked(space) {
                    Section {
                        OrbitSettingsLockedSpaceSection(
                            space: space, spaceAccess: spaceAccess,
                            description: "Unlock \(space.settings.name) to see its extensions.")
                    }
                } else {
                    let installed = extensions.installed(in: space)
                    if installed.isEmpty {
                        Section {
                            ContentUnavailableView {
                                Label("No Extensions", systemImage: "puzzlepiece.extension")
                            } description: {
                                Text("Get extensions from the Chrome Web Store.")
                            } actions: {
                                Button("Browse Extensions") {
                                    extensions.openInBrowser(BrowserExtensions.storeAddress)
                                    onDismiss?()
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        Section("Installed") {
                            ForEach(installed) { item in
                                NavigationLink {
                                    OrbitMobileExtensionDetailView(
                                        browser: browser, space: space, extensions: extensions, item: item)
                                } label: {
                                    HStack(spacing: 12) {
                                        BrowserExtensionIcon(image: extensions.icon(of: item), size: 28)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(verbatim: item.name)
                                            if !item.version.isEmpty {
                                                Text(verbatim: item.version)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Text(item.enabled ? "On" : "Off")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .task(id: item.version) { await extensions.loadIcon(of: item, in: space) }
                            }
                        }
                        Section {
                            Button {
                                extensions.openInBrowser(BrowserExtensions.storeAddress)
                                onDismiss?()
                            } label: {
                                Label("Browse Extensions", systemImage: "plus.circle")
                            }
                        }
                    }
                }
            }
            .task(id: space.id) { extensions.list(space) }
        } else {
            ContentUnavailableView("No Extensions", systemImage: "puzzlepiece.extension")
        }
    }
}

/// Detail screen for a single installed extension on iPhone and iPad.
private struct OrbitMobileExtensionDetailView: View {
    // MARK: - Variables

    let browser: BrowserStore
    let space: SpaceModel
    let extensions: BrowserExtensions
    let item: InstalledExtension

    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingRemoval = false

    private var current: InstalledExtension? {
        extensions.installed(in: space).first { $0.id == item.id }
    }

    // MARK: - Body

    var body: some View {
        if let current {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        BrowserExtensionIcon(image: extensions.icon(of: current), size: 48)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: current.name).font(.headline)
                            if !current.version.isEmpty {
                                Text(verbatim: "Version \(current.version)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !current.description.isEmpty {
                                Text(verbatim: current.description)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    Toggle(
                        "Allow Extension",
                        isOn: Binding(
                            get: { current.enabled },
                            set: { extensions.change(current, $0 ? .enable : .disable, in: space) })
                    )
                    .disabled(!current.changeable)
                }

                if !current.permissions.isEmpty {
                    Section("Permissions") {
                        ExtensionPermissionRows(permissions: current.permissions)
                    }
                }

                if let access = current.siteAccess {
                    Section("Website Access") {
                        Picker(
                            "Use on",
                            selection: Binding(
                                get: { access.onlyOnSites },
                                set: {
                                    extensions.setSites(
                                        ExtensionSiteAccess(onlyOnSites: $0, sites: $0 ? access.sites : []),
                                        of: current, in: space)
                                })
                        ) {
                            Text("Every Website It Asks For").tag(false)
                            Text("Only Websites I Allow").tag(true)
                        }
                        .disabled(!current.changeable)
                        if access.onlyOnSites {
                            ExtensionSiteEntry(access: access) { extensions.setSites($0, of: current, in: space) }
                                .disabled(!current.changeable)
                        }
                        ForEach(access.sites, id: \.self) { site in
                            HStack {
                                Text(verbatim: site).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Remove", systemImage: "minus.circle.fill") {
                                    extensions.setSites(
                                        ExtensionSiteAccess(
                                            onlyOnSites: true, sites: access.sites.filter { $0 != site }),
                                        of: current, in: space)
                                }
                                .accessibilityLabel("Stop Allowing \(site)")
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .disabled(!current.changeable)
                            }
                        }
                    }
                }

                if current.optionsURL != nil || extensions.holdsUpdate(of: current, in: space) {
                    Section {
                        if current.optionsURL != nil {
                            Button {
                                extensions.openOptions(current, in: space, page: nil)
                            } label: {
                                Label("Extension Settings…", systemImage: "gearshape")
                            }
                        }
                        if extensions.holdsUpdate(of: current, in: space) {
                            Button {
                                Task { await extensions.install(current.id, in: space.id) }
                            } label: {
                                Label("Update…", systemImage: "arrow.down.circle")
                            }
                        }
                    }
                }

                copySection(current)

                Section {
                    Button(role: .destructive) {
                        isConfirmingRemoval = true
                    } label: {
                        Label("Remove Extension", systemImage: "trash")
                    }
                    .disabled(!current.changeable)
                }
            }
            .navigationTitle(current.name)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: current.version) { await extensions.loadIcon(of: current, in: space) }
            .confirmationDialog(
                "Remove “\(current.name)”?", isPresented: $isConfirmingRemoval, titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) {
                    extensions.change(current, .remove, in: space)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its settings and data are removed too.")
            }
        }
    }

    @ViewBuilder
    private func copySection(_ current: InstalledExtension) -> some View {
        let spaces = extensions.destinations(for: current, from: space).compactMap(browser.spaceModel)
        if !spaces.isEmpty {
            Section("Add to Space") {
                ForEach(spaces) { other in
                    Button {
                        Task { await extensions.install(current.id, in: other.id) }
                    } label: {
                        Label(other.settings.name, systemImage: other.settings.symbol.nilIfEmpty ?? "circle.grid.2x2")
                    }
                }
            }
        }
    }
}
