import type { SettingsDestination as SettingsPageDestination } from "@ohm/contracts";

// #region Types

/** Where a Settings tab is asked to go: one of its pages, or a Space's page, on the tab of it named. */
export type SettingsDestination =
    | { readonly kind: "page"; readonly destination: SettingsPageDestination }
    | { readonly kind: "space"; readonly spaceId: string; readonly tab?: string };

/** One request for a Settings tab, which carries a revision so the tab takes only a newer one. */
export interface SettingsRequest {
    readonly tabId: string;
    readonly destination: SettingsDestination;
    readonly revision: number;
}

// #endregion

/**
 * Where a Settings tab is asked to go, from the palette's Settings Pages or
 * a menu's Edit Space…: each request names its tab and carries a revision,
 * and the tab takes only a newer one, as the Mac's do. Each window is its
 * own document, so the document keeps one.
 */
export class SettingsRequests {
    // #region Static Variables

    public static readonly shared = new SettingsRequests();

    // #endregion

    // #region Variables

    private latest = $state.raw<SettingsRequest | null>(null);

    /** The latest request, or null before any. */
    public get current(): SettingsRequest | null {
        return this.latest;
    }

    // #endregion

    // #region Constructors

    private constructor() {}

    // #endregion

    // #region Actions - Requests

    /** Asks the Settings tab `tabId` to show `destination`. */
    public request(tabId: string, destination: SettingsDestination): void {
        this.latest = { tabId, destination, revision: (this.latest?.revision ?? 0) + 1 };
    }

    // #endregion
}
