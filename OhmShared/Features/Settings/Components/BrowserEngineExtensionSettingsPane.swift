import SwiftUI

#if os(macOS)
    /// WebKit fallback for the Extensions settings destination.
    /// Excluded from `ChromiumHostFramework` in `project.yml`, where
    /// `ChromiumSiteSections.swift` provides the Chromium extension manager.
    struct BrowserEngineExtensionSettingsPane: View {
        // MARK: - Variables

        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController
        /// The one Space whose extensions the pane shows, or nil to pick one.
        var spaceID: UUID?

        var body: some View {
            Form {
                Section("Manifest V3 Extensions") {
                    Text("Chromium MV3 extensions are managed when running with the Chromium engine host.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }
#endif
