import SwiftUI

struct OrbitSearchSettingsPane: View {
    // MARK: - Static Variables

    private static let popUpWidth: CGFloat = 160

    // MARK: - Variables

    let searchCatalog: BrowserSearchCatalog
    @Bindable private var preferences = BrowserAppPreferenceStore.shared

    var body: some View {
        OrbitSettingsForm {
            engine("Search engine", searchCatalog.defaultProvider, choose: searchCatalog.setDefault)
            engine(
                "Private window search engine", searchCatalog.privateDefaultProvider,
                choose: searchCatalog.setPrivateDefault)

            OrbitSettingsRow("Command bar") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(
                        "Include search engine suggestions",
                        isOn: Binding(
                            get: { searchCatalog.suggestionsEnabled },
                            set: { searchCatalog.setSuggestionsEnabled($0) }
                        )
                    )
                    Toggle("Show Top Hit", isOn: $preferences.palette.showsTopHit)
                    Toggle("Prefer visited sites over search", isOn: $preferences.palette.prefersSitesOverSearch)
                    Toggle("Prefer open tabs", isOn: $preferences.palette.prefersOpenTabs)
                    Toggle("Autocomplete visited addresses", isOn: $preferences.palette.completesInline)
                }
            }
            .orbitSettingsGroup()
        }
    }

    // MARK: - Actions - Rows

    private func engine(
        _ title: LocalizedStringResource, _ provider: SearchProvider?,
        choose: @escaping (SearchProvider) throws -> Void
    ) -> some View {
        OrbitSettingsPopUp(
            title,
            selection: Binding(
                get: { provider?.name ?? "" },
                set: { name in
                    if let chosen = searchCatalog.defaultChoices.first(where: { $0.name == name }) {
                        try? choose(chosen)
                    }
                }
            ),
            width: Self.popUpWidth
        ) {
            ForEach(searchCatalog.defaultChoices, id: \.name) { Text(verbatim: $0.title).tag($0.name) }
        }
    }
}
