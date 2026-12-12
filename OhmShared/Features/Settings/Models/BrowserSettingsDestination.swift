import Foundation

typealias BrowserSettingsDestination = SettingsDestination

extension SettingsDestination: Identifiable {
    var id: String { name }

    @MainActor
    func isProvided(in state: CoreState) -> Bool {
        state.settingsCatalog?.offered.contains(self) == true
    }
}
