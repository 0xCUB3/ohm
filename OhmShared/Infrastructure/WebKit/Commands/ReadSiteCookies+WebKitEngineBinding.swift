import Foundation

extension ReadSiteCookies {
    /// Answers the site's cookies from the store the profile's pages use, or
    /// its store on disk, without creating one the profile does not have, and
    /// with the session cookies the last run of the app left in it. The
    /// core waits for it before it opens a page, so an answer always comes.
    @MainActor func perform(on binding: WebKitEngineBinding) {
        let store = binding.signedInStore(for: profileID)
        Task { [weak binding] in
            let cookies =
                if let store = await store() {
                    await BrowserWebsiteDataStore.siteCookies(of: host, signingInAt: signInHosts, in: store)
                } else { [SiteCookie]() }
            binding?.report(SiteCookiesRead(readingID: readingID, cookies: cookies))
        }
    }
}
