import Foundation
import WebKit

extension ReadSiteCookies {
    /// Answers the site's cookies. The core waits for them before it opens a
    /// page, so an answer always comes.
    @MainActor func perform(on binding: WebKitEngineBinding) {
        let cookies = cookies(keptBy: binding)
        Task { [weak binding] in
            let kept = await cookies()
            binding?.report(SiteCookiesRead(readingID: readingID, cookies: kept))
        }
    }

    /// The site's cookies in the store the profile's pages use, or in its store
    /// on disk, without creating one the profile does not have. A store no page
    /// opened yet lacks the session cookies the last run saved, which join the
    /// answer and stay out of the store, where an erasure could miss them.
    @MainActor func cookies(keptBy binding: WebKitEngineBinding) -> @MainActor () async -> [SiteCookie] {
        let isOpen = binding.openStore(for: profileID) != nil
        let store = binding.existingStore(for: profileID, ephemeral: false)
        return { [sessionCookies = binding.sessionCookies] in
            guard let store = await store() else { return [] }
            let kept = await BrowserWebsiteDataStore.siteCookies(of: host, signingInAt: signInHosts, in: store)
            let saved = isOpen ? [] : sessionCookies.load(for: profileID)
            guard !saved.isEmpty else { return kept }
            let aside = WKWebsiteDataStore.nonPersistent()
            await BrowserWebsiteDataStore.restoreSessionCookies(saved, into: aside)
            let restored = await BrowserWebsiteDataStore.siteCookies(of: host, signingInAt: signInHosts, in: aside)
            return kept + BrowserWebsiteDataStore.cookies(restored, absentFrom: kept)
        }
    }
}
