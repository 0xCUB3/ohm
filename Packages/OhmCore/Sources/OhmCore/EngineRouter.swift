import Foundation

/// Picks WebKit or the Chromium compatibility engine for a URL. Pure and deterministic.
public enum EngineRouter {
    /// FairPlay DRM streaming only works in WebKit, so these ignore pins and capability requests.
    private static let fairPlayHosts = [
        "netflix.com", "tv.apple.com", "disneyplus.com", "max.com", "hulu.com", "primevideo.com"
    ]
    private static let compatibilityHosts = ["discord.com", "chromewebstore.google.com"]

    public static func isFairPlayHost(_ url: URL) -> Bool {
        let host = PublicSuffix.normalizedHost(url.host ?? "")
        return fairPlayHosts.contains { PublicSuffix.isHost(host, orUnder: $0) }
    }

    public static func engine(for url: URL, sitePolicy: SitePolicy?, requiresChromiumCapability: Bool) -> BrowserEngine {
        let host = PublicSuffix.normalizedHost(url.host ?? "")
        let fairPlay = isFairPlayHost(url)
        var guardState = EnginePolicyGuard()

        if !fairPlay, let pin = sitePolicy?.enginePin {
            guardState.route(fairPlay: false, pinnedCompat: pin == .compatibility, needsCompat: false)
            return guardState.selectedCompatibility ? .compatibility : .webkit
        }

        let needsCompat = requiresChromiumCapability || compatibilityHosts.contains { PublicSuffix.isHost(host, orUnder: $0) }
        guardState.route(fairPlay: fairPlay, pinnedCompat: false, needsCompat: needsCompat)
        return guardState.selectedCompatibility ? .compatibility : .webkit
    }
}
