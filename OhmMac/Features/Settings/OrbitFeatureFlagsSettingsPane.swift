import SwiftUI

/// WebKit's feature flags, laid out as Safari lays out its own.
struct OrbitFeatureFlagsSettingsPane: View {
    // MARK: - Variables

    private let store = BrowserWebKitFeatureFlagStore.active
    @State private var query = ""

    private var matches: [BrowserWebKitFeatureFlag] {
        query.isEmpty ? store.features : store.features.filter { $0.searchText.localizedStandardContains(query) }
    }

    var body: some View {
        let groups = Dictionary(grouping: matches, by: \.category).sorted { $0.key.title < $1.key.title }
        OrbitSettingsTable(searchText: $query, emptyMessage: matches.isEmpty ? "No Feature Flags" : nil) {
            ForEach(groups, id: \.key) { category, flags in
                Section(category.title) {
                    ForEach(flags) { flag in
                        HStack {
                            Toggle(
                                flag.name,
                                isOn: Binding(
                                    get: { store.override(for: flag)?.value ?? flag.defaultValue },
                                    set: { store.setOverride(override(for: flag, isOn: $0), for: flag) }
                                ))
                            Spacer()
                            Text(verbatim: flag.status.title).foregroundStyle(.secondary)
                        }
                        .orbitSettingsTableRow()
                        .help(flag.details)
                    }
                }
            }
        } footer: {
            if store.requiresRestart {
                Text("Changes apply after you reopen Ohm.").font(.subheadline).foregroundStyle(.secondary)
            }
            Button("Reset Feature Flags") { store.resetAll() }.disabled(!store.hasOverrides)
        }
    }

    // MARK: - Actions - Overrides

    /// Nothing where WebKit's own default already says `isOn`, except for the frame rate flag, whose default Ohm sets.
    private func override(for flag: BrowserWebKitFeatureFlag, isOn: Bool) -> BrowserWebKitFeatureFlagOverride? {
        let isWebKitDefault =
            isOn == flag.defaultValue
            && flag.key != BrowserWebKitFeatureFlagStore.preferPageRenderingUpdatesNear60FPSKey
        return isWebKitDefault ? nil : isOn ? .enabled : .disabled
    }
}
