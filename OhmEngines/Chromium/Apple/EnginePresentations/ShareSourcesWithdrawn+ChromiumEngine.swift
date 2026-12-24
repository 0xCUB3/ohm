#if OHM_CHROMIUM_HOST
    import Foundation

    extension ShareSourcesWithdrawn {
        @MainActor func present(on engine: ChromiumEngine) {
            // An offer is answered as it arrives, so none is left to take down.
        }
    }
#endif
