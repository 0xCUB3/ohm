#if OHM_CHROMIUM_HOST
    import Foundation

    extension InspectorClosed {
        /// Nothing in Ohm's window follows which inspector is open.
        @MainActor func present(on engine: ChromiumEngine) {}
    }
#endif
