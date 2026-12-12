import type { SidebarLandingPlace, SidebarListGap, SidebarSplitSlot } from "@ohm/contracts";

/** The destination and the visual feedback it asks of the sidebar or page row. */
export class SidebarLiftAim {
    // #region Variables

    /** The destination the core validates at release. */
    public readonly destination: SidebarLandingPlace;
    /** The gap that makes room, if any. */
    public readonly gap: SidebarListGap | null;
    /** The collapsed folder whose centre is under the pointer. */
    public readonly folderId: string | null;
    /** The tab whose centre is under the pointer. */
    public readonly tabId: string | null;
    /** The opening among the window's cards. */
    public readonly split: SidebarSplitSlot | null;
    /** The other Space under the pointer. */
    public readonly spaceId: string | null;

    // #endregion

    // #region Constructors

    /** Carries the typed destination and its geometry. */
    public constructor(
        destination: SidebarLandingPlace,
        gap: SidebarListGap | null,
        folderId: string | null,
        tabId: string | null,
        split: SidebarSplitSlot | null,
        spaceId: string | null,
    ) {
        this.destination = destination;
        this.gap = gap;
        this.folderId = folderId;
        this.tabId = tabId;
        this.split = split;
        this.spaceId = spaceId;
    }

    // #endregion
}
