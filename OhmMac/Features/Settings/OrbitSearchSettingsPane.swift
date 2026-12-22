import SwiftUI

struct OrbitSearchSettingsPane: View {
    // MARK: - Static Variables

    private static let popUpWidth: CGFloat = 160

    // MARK: - Variables

    let searchCatalog: BrowserSearchCatalog

    var body: some View {
        OrbitSettingsForm {
            engine("Search engine", searchCatalog.defaultProvider, choose: searchCatalog.setDefault)
            engine(
                "Private window search engine", searchCatalog.privateDefaultProvider,
                choose: searchCatalog.setPrivateDefault)

            OrbitSettingsRow("Command bar") {
                Toggle(
                    "Include search engine suggestions",
                    isOn: Binding(
                        get: { searchCatalog.suggestionsEnabled },
                        set: { searchCatalog.setSuggestionsEnabled($0) }
                    )
                )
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
