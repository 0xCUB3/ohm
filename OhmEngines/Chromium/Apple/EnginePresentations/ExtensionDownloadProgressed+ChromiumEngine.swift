#if OHM_CHROMIUM_HOST
    import Foundation

    extension ExtensionDownloadProgressed {
        @MainActor func present(on engine: ChromiumEngine) {
            // Only the desktop interface shows how far a package got.
        }
    }
#endif
