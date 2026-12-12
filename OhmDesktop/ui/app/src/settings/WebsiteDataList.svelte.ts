import { untrack } from "svelte";

import {
    BrowsingDataCategory,
    DeleteSiteData,
    type Intent,
    ReadWebsiteData,
    SettingsLabel,
    type SpaceState,
    type StoredSite,
    TextFormat,
    WebsiteDataMenu,
    WebsiteDataRemoval,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import { WindowQuestions } from "../shell/questions/WindowQuestions.svelte";
import { SiteDataAnswers } from "../shell/SiteDataAnswers";
import { type SettingsRequest, SettingsRequestQuestion } from "./SettingsRequestQuestion";

// #region Types

/** One listing of a profile's sites: the sites, sorted by name, or null until it ends, and whether every engine listed its own. */
interface WebsiteDataListing {
    readonly profileId: string;
    readonly sites: readonly StoredSite[] | null;
    readonly complete: boolean;
}

// #endregion

/**
 * The sites that keep data in a Space's profile (`SettingsSurface.websiteData`),
 * as the Mac's BrowserWebsiteDataList and BrowserWebsiteDataSection hold and
 * show them: listed when the surface shows and again whenever a deletion
 * ends, found by the person's words, removed one at a time, or all at once
 * after the question the core asks (`WebsiteDataRemoval`), and what a
 * removal or a listing left out, all in the core's words.
 */
export class WebsiteDataList implements SettingsRequest {
    // #region Static Variables

    private static readonly textFormat = TextFormat.shared;

    /** What a site's Remove clears: what each site keeps. */
    private static readonly bySite = BrowsingDataCategory.all.filter((category) => category.clearsBySite);

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly menus: CoreMenuPresenter;
    private readonly spaceOf: () => SpaceState;
    private listing = $state.raw<WebsiteDataListing | null>(null);
    private removing = $state(false);
    private failed = $state(false);
    private latest = "";

    /** The request Remove All asked the core about last, which confirming it sends. */
    private asked = "";

    /** How many deletions have ended, which changes only when one ends, so following it reads no other change. */
    private readonly deletionsEnded = $derived.by(() => this.session.state.deletionsEnded);

    /** The profile the Space browses with, which changes only when the Space does. */
    private readonly profileId = $derived.by(() => this.spaceOf().profileId);

    /** The words that find a site, which the field holds. */
    public query = $state("");

    /** The field's placeholder and accessible name. */
    public readonly searchTitle = SettingsLabel.searchWebsites.text;
    public readonly removeTitle = SettingsLabel.remove.text;
    public readonly removeAllTitle = SettingsLabel.removeAllEllipsis.text;
    public readonly failureText = SettingsLabel.websiteDataNotAllRemoved.text;
    public readonly missingText = SettingsLabel.someSitesMissing.text;
    public readonly emptyText = SettingsLabel.noWebsiteData.text;
    public readonly loadingName = SettingsLabel.loading.text;

    /** The Space's sites, sorted by name, or null until the listing of its profile ends. */
    public get sites(): readonly StoredSite[] | null {
        const listed = this.listing;
        return listed?.profileId === this.spaceOf().profileId ? listed.sites : null;
    }

    /** Whether the listing ended. */
    public get isListed(): boolean {
        return this.sites !== null;
    }

    /** Whether every engine listed its own sites; one that could not may hide some. */
    public get isComplete(): boolean {
        return this.listing?.profileId !== this.spaceOf().profileId || this.listing.complete;
    }

    /** Whether the Space keeps no data and every engine said so. */
    public get isEmpty(): boolean {
        return this.sites?.length === 0 && this.isComplete;
    }

    /** Whether the field and the sites show: some site keeps data. */
    public get hasSites(): boolean {
        return (this.sites?.length ?? 0) > 0;
    }

    /** The sites the person's words find, every site while there are none. */
    public get matching(): readonly StoredSite[] {
        const wanted = this.query.trim().toLowerCase();
        return (this.sites ?? []).filter((site) => !wanted || site.site.toLowerCase().includes(wanted));
    }

    /** Whether a removal runs now, during which nothing more is removed. */
    public get isRemoving(): boolean {
        return this.removing;
    }

    /** Whether the last removal left something an engine could not clear. */
    public get removalFailed(): boolean {
        return this.failed;
    }

    /** Whether the Space's profile keeps its data only in memory, as a private window's does. */
    private get ephemeral(): boolean {
        return this.session.state.workspaces.get(this.session.workspaceId)?.kind.isPrivate ?? false;
    }

    // #endregion

    // #region Constructors

    /**
     * The sites of the Space `spaceOf` answers, listed as the surface that
     * makes this shows and again as the Space or the deletions change, whose
     * site menus open on the window's `menus`.
     */
    public constructor(session: Session, menus: CoreMenuPresenter, spaceOf: () => SpaceState) {
        this.session = session;
        this.menus = menus;
        this.spaceOf = spaceOf;
        $effect(() => this.follow());
    }

    // #endregion

    // #region Actions - Listing

    /** Lists the sites again when the Space's profile changes or a deletion ends, as a site's Remove from its menu ends one. */
    private follow(): void {
        void this.profileId;
        void this.deletionsEnded;
        untrack(() => {
            if (this.listing?.profileId !== this.spaceOf().profileId) this.failed = false;
            this.read();
        });
    }

    /** Asks every engine for the sites of the Space's profile; only the newest listing lands. */
    public read(): void {
        const profileId = this.spaceOf().profileId;
        const requestId = crypto.randomUUID();
        this.latest = requestId;
        this.session.core
            .send(ReadWebsiteData({ requestId, profileId, ephemeral: this.ephemeral, host: null }))
            .then(() => new SiteDataAnswers(this.session.core).websiteData(requestId))
            .then(
                (found) => {
                    if (this.latest !== requestId) return;
                    const previous = this.listing?.profileId === profileId ? this.listing.sites : null;
                    const sites = found
                        ? [...found.sites].sort((left, right) => left.site.localeCompare(right.site))
                        : null;
                    this.listing = { profileId, sites: sites ?? previous ?? [], complete: found?.complete ?? false };
                },
                (error: unknown) => {
                    if (this.latest !== requestId) return;
                    if (!(error instanceof CoreRejection)) throw error;
                    this.listing = { profileId, sites: [], complete: false };
                },
            );
    }

    /** What `site` keeps, as a list in the person's language, as the Mac's row lists it. */
    public kinds(site: StoredSite): string {
        return new Intl.ListFormat(navigator.language, { type: "conjunction" }).format(
            site.kinds.map((kind) => kind.title),
        );
    }

    /** The accessible name of `site`'s Remove. */
    public removeName(site: StoredSite): string {
        return WebsiteDataList.textFormat.format(SettingsLabel.removeDataForSite.text, [site.site]);
    }

    /** Opens the core's menu of `site` where the person asked for it. */
    public openMenu(site: StoredSite, event: MouseEvent): void {
        const profileId = this.spaceOf().profileId;
        this.menus.openAt(event, WebsiteDataMenu({ profileId, ephemeral: this.ephemeral, site: site.site }));
    }

    // #endregion

    // #region Actions - Removing

    /** Removes what `site` keeps. */
    public remove(site: StoredSite): void {
        const requestId = crypto.randomUUID();
        this.removeWith(
            DeleteSiteData({
                requestId,
                profileId: this.spaceOf().profileId,
                ephemeral: this.ephemeral,
                hosts: [site.site],
                categories: WebsiteDataList.bySite,
            }),
            requestId,
        );
    }

    /** Asks the core the question Remove All asks first, and asks it on the window's question sheet. */
    public async askRemoveAll(): Promise<void> {
        const requestId = crypto.randomUUID();
        const question = WebsiteDataRemoval({
            workspaceId: this.session.workspaceId,
            spaceId: this.spaceOf().id,
            requestId,
        });
        const commit = await this.session.core.query(question).catch((error: unknown) => {
            if (error instanceof CoreRejection) return null;
            throw error;
        });
        if (!commit) return;
        this.asked = requestId;
        WindowQuestions.of(this.session)?.ask(new SettingsRequestQuestion(commit, this));
    }

    /** Sends the removal Remove All's question confirmed. */
    public send(intent: Intent): void {
        this.removeWith(intent, this.asked);
    }

    /** Sends a removal `requestId` names, and says whether it left anything. */
    private removeWith(intent: Intent, requestId: string): void {
        if (this.removing) return;
        this.removing = true;
        void this.session.core
            .send(intent)
            .then(
                () => new SiteDataAnswers(this.session.core).deletion(requestId),
                () => false,
            )
            .then((deleted) => {
                this.failed = !deleted;
                this.removing = false;
            });
    }

    // #endregion
}
