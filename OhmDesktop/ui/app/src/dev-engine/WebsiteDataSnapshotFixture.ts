import {
    DataErased,
    type EraseBrowsingData,
    type EraseSiteData,
    type ReadSiteData,
    SiteDataRead,
    type StoredSite,
    WebsiteDataKind,
} from "@ohm/contracts";
import type { RegisteredEngine } from "@ohm/core-client";

// #region Types

/** Where the snapshot harness reaches the fixture of the session that asked for it. */
interface WebsiteDataSnapshotFixtureHost {
    ohmWebsiteDataSnapshotFixture?: WebsiteDataSnapshotFixture;
}

// #endregion

/**
 * Website data the development engine keeps for the desktop snapshot harness,
 * which a sandboxed frame cannot: each profile starts with the same three
 * sites, a reading lists what is left, and an erasure removes what it names
 * and reports through the engine's transport as a real engine does. The
 * harness may hold the next erasure's report, to capture a request in
 * progress, or have it fail, to capture what a partial erasure says.
 */
export class WebsiteDataSnapshotFixture {
    // #region Static Variables

    /** What every profile keeps until an erasure removes it. */
    private static readonly seeded: readonly StoredSite[] = [
        { site: "alpha.ohm.test", kinds: [WebsiteDataKind.cookies, WebsiteDataKind.storage] },
        { site: "beta.ohm.test", kinds: [WebsiteDataKind.cache] },
        { site: "news.ohm.test", kinds: [WebsiteDataKind.cookies, WebsiteDataKind.cache] },
    ];

    // #endregion

    // #region Variables

    private readonly kept: Map<string, readonly StoredSite[]>;
    private holding: boolean;
    private failing: boolean;
    private readonly held: (() => void)[];

    /** How many erasure reports wait to be released. */
    public get heldErasures(): number {
        return this.held.length;
    }

    // #endregion

    // #region Constructors

    private constructor() {
        this.kept = new Map();
        this.holding = false;
        this.failing = false;
        this.held = [];
    }

    // #endregion

    // #region Actions - Installing

    /** Makes the fixture of this session, where the harness reaches it. */
    public static install(): WebsiteDataSnapshotFixture {
        const host = globalThis as WebsiteDataSnapshotFixtureHost;
        return (host.ohmWebsiteDataSnapshotFixture = new WebsiteDataSnapshotFixture());
    }

    // #endregion

    // #region Actions - Harness

    /** Holds the reports of the erasures that follow until `release`. */
    public hold(): void {
        this.holding = true;
    }

    /** Reports every held erasure, and reports the ones that follow at once. */
    public release(): void {
        this.holding = false;
        for (const report of this.held.splice(0)) report();
    }

    /** Has the next erasure report that it left something behind. */
    public failNext(): void {
        this.failing = true;
    }

    // #endregion

    // #region Actions - Engine

    /** Lists the sites `command`'s profile keeps. */
    public read(command: ReadSiteData, engine: RegisteredEngine): void {
        void engine.report(
            SiteDataRead({ readingId: command.readingId, sites: this.sitesOf(command.profileId), read: true }),
        );
    }

    /** Removes the sites `command` names from its profile. */
    public eraseSites(command: EraseSiteData, engine: RegisteredEngine): void {
        const removed = new Set(command.hosts);
        const left = this.sitesOf(command.profileId).filter((site) => !removed.has(site.site));
        this.erase(command.profileId, left, command.erasureId, engine);
    }

    /** Removes every site of `command`'s profile where it erases what sites keep, or nothing where it erases only history. */
    public eraseBrowsing(command: EraseBrowsingData, engine: RegisteredEngine): void {
        const bySite = command.categories.some((category) => category.clearsBySite);
        this.erase(command.profileId, bySite ? [] : this.sitesOf(command.profileId), command.erasureId, engine);
    }

    private erase(profileId: string, left: readonly StoredSite[], erasureId: string, engine: RegisteredEngine): void {
        const erased = !this.failing;
        this.failing = false;
        const report = (): void => {
            this.kept.set(profileId, left);
            void engine.report(DataErased({ erasureId, erased }));
        };
        if (this.holding) this.held.push(report);
        else report();
    }

    private sitesOf(profileId: string): readonly StoredSite[] {
        return this.kept.get(profileId) ?? WebsiteDataSnapshotFixture.seeded;
    }

    // #endregion
}
