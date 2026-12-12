import {
    SetSiteContentBlocking,
    SettingsLabel,
    type SiteContentBlocking,
    type SiteOrigin,
    TextFormat,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";

/**
 * The sites where Ohm blocks nothing, with search over long lists and a
 * button to turn blocking back on, as the Mac's
 * BrowserBlockingSitesSettingsSection presents them (`SettingsSurface.blockingSites`).
 */
export class BlockingSitesModel {
    // #region Static Variables

    /** How many sites the section lists before it offers a field that finds one. */
    private static readonly searchableCount = 10;
    private static readonly textFormat = TextFormat.shared;
    /** The port each scheme takes when an address names none, which a site's name leaves out. */
    private static readonly defaultPorts: Readonly<Record<string, number>> = { http: 80, https: 443 };

    // #endregion

    // #region Variables

    private readonly session: Session;

    /** Placeholder and accessibility label for the site search field. */
    public readonly searchPlaceholder = SettingsLabel.searchSites.text;

    /** Current search filter text. */
    public query = $state("");

    /** Distinct sites with blocking off, one row per origin. */
    public get uniqueSites(): readonly SiteContentBlocking[] {
        const seen = new Set<string>();
        return this.session.state.blockingSites.filter((site) => {
            const key = BlockingSitesModel.originName(site.origin);
            if (seen.has(key)) return false;
            seen.add(key);
            return true;
        });
    }

    /** Whether there are enough sites to show the search field. */
    public get isSearchable(): boolean {
        return this.uniqueSites.length > BlockingSitesModel.searchableCount;
    }

    /** Sites matching the current search filter, or all unique sites when not searching. */
    public get matches(): readonly SiteContentBlocking[] {
        const wanted = this.query.trim().toLowerCase();
        if (!this.isSearchable || !wanted) return this.uniqueSites;
        return this.uniqueSites.filter((site) =>
            BlockingSitesModel.originName(site.origin).toLowerCase().includes(wanted),
        );
    }

    /** Empty-state notice when there are no sites or no matches, else null. */
    public get emptyNotice(): string | null {
        if (this.uniqueSites.length === 0) return SettingsLabel.noBlockingSites.text;
        if (this.matches.length === 0) return SettingsLabel.noSitesFound.text;
        return null;
    }

    // #endregion

    // #region Constructors

    /** Creates the blocking-off sites model for `session`. */
    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Reading

    /** Display name for `site`'s origin. */
    public displayName(site: SiteContentBlocking): string {
        return BlockingSitesModel.originName(site.origin);
    }

    /** Accessibility label and tooltip for turning blocking back on for `site`. */
    public turnOnLabel(site: SiteContentBlocking): string {
        return BlockingSitesModel.textFormat.format(SettingsLabel.turnOnBlockingForSite.text, [this.displayName(site)]);
    }

    // #endregion

    // #region Actions - Editing

    /** Updates the site search query. */
    public setQuery(value: string): void {
        this.query = value;
    }

    /** Turns content blocking back on for `site` everywhere. */
    public turnOnBlocking(site: SiteContentBlocking): void {
        void this.session.core
            .send(SetSiteContentBlocking({ spaceId: site.spaceId, origin: site.origin, blocks: true }))
            .catch((error: unknown) => {
                if (!(error instanceof CoreRejection)) throw error;
            });
    }

    // #endregion

    // #region Actions - Names

    /** A site as the core names it (`SiteOrigin.DisplayName`): its scheme and host, with a port that is not the scheme's own. */
    private static originName(origin: SiteOrigin): string {
        const base = `${origin.scheme}://${origin.host}`;
        return BlockingSitesModel.defaultPorts[origin.scheme] === origin.port ? base : `${base}:${origin.port}`;
    }

    // #endregion
}
