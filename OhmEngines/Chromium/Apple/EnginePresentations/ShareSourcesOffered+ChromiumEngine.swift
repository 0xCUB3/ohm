#if OHM_CHROMIUM_HOST
    import Foundation

    extension ShareSourcesOffered {
        /// Goes straight to the system's picker of windows and displays, as
        /// Safari does. The engine answers the page with what the person picks
        /// there, or with a refusal when they pick nothing, and macOS shows
        /// that sharing is on and stops it. A page nobody shows is refused.
        @MainActor func present(on engine: ChromiumEngine) {
            let choice: ShareSourceChoice = engine.presentedPage(pageID) == nil ? .cancel : .windowOrScreen
            engine.pages?.request(
                ChooseShareSource(pageID: pageID, shareID: shareID, choice: choice, tabPageID: nil, audio: false))
        }
    }
#endif
