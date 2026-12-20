import SwiftUI

#if os(macOS)
    /// Fallback for the Extensions settings destination when no engine provides extensions.
    struct BrowserEngineExtensionSettingsPane: View {
        // MARK: - Variables

        let browser: BrowserStore
        let spaceAccess: BrowserSpaceAccessController
        /// The one Space whose extensions the pane shows, or nil to pick one.
        var spaceID: UUID?

        var body: some View {
            ContentUnavailableView(
                "No Extensions",
                systemImage: "puzzlepiece.extension",
                description: Text("No extensions are available for the active browser engine.")
            )
        }
    }
#endif
