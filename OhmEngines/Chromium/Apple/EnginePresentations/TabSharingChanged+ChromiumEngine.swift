#if OHM_CHROMIUM_HOST
    import Foundation

    extension TabSharingChanged {
        @MainActor func present(on engine: ChromiumEngine) {
            // Only the desktop interface offers tabs to share.
        }
    }
#endif
