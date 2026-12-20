import Foundation

/// What a page's actions offer for ads and trackers on the site the page
/// shows: to stop blocking them there, or to block them again. It is offered
/// only where the page's Space blocks, for a website; the Space-wide switch
/// lives in the Space's privacy settings.
struct SiteContentBlockingSwitch: Equatable {
    // MARK: - Variables

    let spaceID: UUID
    let origin: SiteOrigin
    /// Whether the Space blocks on the site now.
    let blocks: Bool

    /// What the action says it does, naming the site by its host.
    var title: LocalizedStringResource {
        blocks ? "Turn Off Blocking on \(origin.host)" : "Turn On Blocking on \(origin.host)"
    }

    /// Localized label for Orbit's per-site Ad Blocker menus and command palettes (distinct from `title`,
    /// which uses the core's "Turn Off/On Blocking" wording for site controls).
    var menuTitle: String {
        blocks
            ? String(localized: "Pause Ad Blocker on \(origin.host)")
            : String(localized: "Resume Ad Blocker on \(origin.host)")
    }

    /// SF Symbol for the per-site Ad Blocker menu item.
    var menuSystemImage: String {
        blocks ? "shield.slash" : "shield.checkmark"
    }

    /// What the action sends the core.
    var intent: SetSiteContentBlocking {
        SetSiteContentBlocking(spaceID: spaceID, origin: origin, blocks: !blocks)
    }

    // MARK: - Initializers

    /// The switch for a page of `spaceID` showing `url`, or nil where none is
    /// offered: no page, a page that shows no website, or a Space that blocks
    /// nothing.
    @MainActor
    init?(core: OhmKernel, spaceID: UUID?, url: URL?) {
        guard let spaceID, let url, url.webScheme != nil,
            let origin = SiteOrigin(url: url),
            (try? core.query(ContentBlockingApplies(spaceID: spaceID, origin: nil))) == true
        else { return nil }
        self.spaceID = spaceID
        self.origin = origin
        blocks = (try? core.query(ContentBlockingApplies(spaceID: spaceID, origin: origin))) ?? true
    }
}
