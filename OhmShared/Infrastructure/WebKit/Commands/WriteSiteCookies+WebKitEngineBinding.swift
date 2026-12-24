import Foundation

extension WriteSiteCookies {
    /// Keeps the cookies in the store the page the core opens next browses in.
    /// A session's cookies go with the store's last holder, so this holds it
    /// until the core, hearing the answer, has had the page made.
    @MainActor func perform(on binding: WebKitEngineBinding) {
        let store = binding.store(for: profileID)
        BrowserWebsiteDataStore.keep(cookies, in: store) { [weak binding] in
            withExtendedLifetime(store) {
                binding?.report(SiteCookiesWritten(writingID: writingID))
            }
        }
    }
}
