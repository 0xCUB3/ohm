import type { DevicePlatform, LaunchWindowPlan, LookTiles, SetupEntry } from "@ohm/contracts";
import type { CoreState, ShellUpdateSettings } from "@ohm/core-client";
import type { OhmKernel, ShellTransport } from "@ohm/core-client";

import type { WindowAppearance } from "./appearance/WindowAppearance.svelte";
import type { ComparisonGuests } from "./comparison/ComparisonGuests";
import { CoreVersions } from "./core/CoreVersions";
import type { HeldAnswer } from "./core/HeldAnswer.svelte";
import type { DevEngine } from "./dev-engine/DevEngine";
import type { QuickWindowRequest } from "./quick-window/QuickWindowRequest";
import type { SettingsDestinations } from "./settings/SettingsDestinations";
import { PageHistorySwipes } from "./shell/PageHistorySwipes.svelte";
import type { FaviconColorReader } from "./shell/Sidebar/FaviconColorReader";
import type { SpacePaints } from "./spaces/SpacePaints.svelte";
import type { WindowRole } from "./WindowRole";

// #region Types

/** What a question to the core goes through: the core, and in Ohm's Chromium the shell that hosts it. */
export interface CoreConnection {
    readonly core: OhmKernel;
    /** Ohm's Chromium, which embeds each page's own surface. */
    readonly shell: ShellTransport | null;
}

/** Catalogs that a Settings tab or Setup needs before presenting its content. */
export interface SessionCatalogs {
    readonly settings: SettingsDestinations;
    readonly looks: HeldAnswer<LookTiles>;
}

interface SessionSource extends CoreConnection {
    /** The running build's installer metadata, when packaged. */
    readonly installedBuild: ShellUpdateSettings | null;
    /** The device platform this host runs on, carrying platform capability facts from the core. */
    readonly platform: DevicePlatform;
    /** This device's appearance, kept current from the core's `DeviceAppearanceChanged`. */
    readonly appearance: WindowAppearance;
    /** Cached favicon and site-theme colors answered by the core for pinned tiles. */
    readonly faviconColors: FaviconColorReader;
    /** The paint each Space wears as this window draws it, dimmed or its own. */
    readonly paints: SpacePaints;
    readonly workspaceId: string;
    /** The core's window: this one, or for a Quick Window the browser window its pages open beside. */
    readonly windowId: string;
    /** What the window does as the kind of window the shell opened. */
    readonly role: WindowRole;
    /** The identity the shell gives this window, which is `windowId` but for a Quick Window. */
    readonly shellWindowId: string;
    /** What a Quick Window shows; null for any other window. */
    readonly quick: QuickWindowRequest | null;
    /** The development engine's frames, outside Ohm's Chromium. */
    readonly engine: DevEngine | null;
    readonly guests: ComparisonGuests | null;
    /** Set once the window is closing, when it opens no more pages. */
    readonly closing: { current: boolean };
    /** The launch this window holds back for first-run Setup, until Setup finishes and opens it. */
    readonly setup: { current: HeldLaunch | null };
    readonly catalogs: Promise<SessionCatalogs>;
}

/** A launch held for Setup: the setup it opens, and the windows it opens once Setup finishes. */
export interface HeldLaunch {
    readonly entry: SetupEntry;
    readonly plan: LaunchWindowPlan;
}

// #endregion

/** The core workspace and the objects a window follows while it is open. */
export class Session implements CoreConnection {
    // #region Variables

    private readonly source: SessionSource;
    private preparedCatalogs: SessionCatalogs | null = null;
    private versions?: CoreVersions;

    public readonly core: OhmKernel;
    public readonly installedBuild: ShellUpdateSettings | null;
    public readonly platform: DevicePlatform;
    public readonly appearance: WindowAppearance;
    public readonly faviconColors: FaviconColorReader;
    public readonly historySwipes: PageHistorySwipes;
    public readonly paints: SpacePaints;
    public readonly workspaceId: string;
    public readonly windowId: string;
    public readonly role: WindowRole;
    public readonly shellWindowId: string;
    public readonly quick: QuickWindowRequest | null;
    public readonly engine: DevEngine | null;
    public readonly guests: ComparisonGuests | null;
    public readonly closing: { current: boolean };
    public readonly setup: { current: HeldLaunch | null };
    /** Settles once Settings and Setup can use their session catalogs. */
    public readonly catalogs: Promise<SessionCatalogs>;

    /** The installer's reported version, or the interface build's version in a development session. */
    public get buildVersion(): string {
        return this.installedBuild?.version ?? __OHM_VERSION__;
    }

    /** Catalogs already answered, if their consumers can draw immediately. */
    public get readyCatalogs(): SessionCatalogs | null {
        return this.preparedCatalogs;
    }

    /** The catalogs after the surface preparing them has waited for its answers. */
    public get presentedCatalogs(): SessionCatalogs {
        if (!this.preparedCatalogs) throw new Error("The window's presentation catalogs are still pending.");
        return this.preparedCatalogs;
    }

    /** The native transport, established before mounting the window, or null in a development browser. */
    public get shell(): ShellTransport | null {
        return this.source.shell;
    }

    /** The core's version, followed after each batch it publishes. */
    public get coreVersion(): number {
        return this.followed.coreVersion;
    }

    /** The read model. Derive the records read from its maps, which change in place. */
    public get state(): CoreState {
        return this.followed.state;
    }

    /** The development engine's frames' version, followed as the core's is. */
    public get engineVersion(): number {
        return this.followed.engineVersion;
    }

    private get followed(): CoreVersions {
        return (this.versions ??= new CoreVersions(this));
    }

    // #endregion

    // #region Constructors

    public constructor(source: SessionSource) {
        this.source = source;
        this.core = source.core;
        this.installedBuild = source.installedBuild;
        this.platform = source.platform;
        this.appearance = source.appearance;
        this.faviconColors = source.faviconColors;
        this.paints = source.paints;
        this.workspaceId = source.workspaceId;
        this.windowId = source.windowId;
        this.role = source.role;
        this.shellWindowId = source.shellWindowId;
        this.quick = source.quick;
        this.engine = source.engine;
        this.guests = source.guests;
        this.closing = source.closing;
        this.setup = source.setup;
        this.historySwipes = new PageHistorySwipes(this);
        this.catalogs = source.catalogs.then((catalogs) => {
            this.preparedCatalogs = catalogs;
            return catalogs;
        });
    }

    // #endregion
}
