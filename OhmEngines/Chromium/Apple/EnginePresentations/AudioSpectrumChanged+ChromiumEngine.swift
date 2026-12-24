#if OHM_CHROMIUM_HOST
    import Foundation

    extension AudioSpectrumChanged {
        @MainActor func present(on engine: ChromiumEngine) {
            // Only the desktop interface draws a page's sound.
        }
    }
#endif
