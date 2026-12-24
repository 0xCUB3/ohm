#if OHM_CHROMIUM_HOST
    import Foundation

    extension RequestsBlocked {
        @MainActor func present(on engine: ChromiumEngine) {
            engine.presentedPage(pageID)?.observer(
                BrowserPageRequestsBlocked(startsDocument: startsDocument, hosts: hosts))
        }
    }
#endif
