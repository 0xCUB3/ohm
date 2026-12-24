import Foundation

typealias BrowserSettingsDestination = SettingsDestination

extension SettingsDestination: Identifiable {
    var id: String { name }
}
