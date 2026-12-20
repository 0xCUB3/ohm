#if OHM_CHROMIUM_HOST
    import SwiftUI

    extension BrowserEngineRegistration {
        /// Selected by the process composition, never by synced Space records.
        static var current: BrowserAdapterRegistration { chromium }
    }
#endif
