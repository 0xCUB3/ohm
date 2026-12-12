import type { SpaceState } from "@ohm/contracts";

import type { SpacePager } from "../SpacePager";

/**
 * The Mac's SpacePageStrip: the Spaces in the order the pager runs along,
 * and the places where a Space and the next show the same pinned tab of
 * their group, which count as one.
 */
export class ContentStripOrder {
    // #region Variables

    /** The pager's order, including a jump's temporary placement. */
    public readonly ids: readonly string[];
    private readonly shared: ReadonlySet<number>;
    private readonly pager: SpacePager;

    // #endregion

    // #region Constructors

    /** Groups adjacent cards that show the very same pin in a shared profile. */
    public constructor(
        pager: SpacePager,
        order: readonly string[],
        spaces: readonly SpaceState[],
        shownPins: ReadonlyMap<string, string>,
    ) {
        this.pager = pager;
        this.ids = order;
        const byId = new Map(spaces.map((space) => [space.id, space]));
        const shared = new Set<number>();
        for (let index = 0; index < order.length - 1; index++) {
            const space = byId.get(order[index]);
            const next = byId.get(order[index + 1]);
            const pin = shownPins.get(order[index]);
            if (
                space &&
                next &&
                space.profileId === next.profileId &&
                pin !== undefined &&
                pin === shownPins.get(order[index + 1])
            ) {
                shared.add(index);
            }
        }
        this.shared = shared;
    }

    // #endregion

    // #region Actions - Placement

    /** Where the strip stands at `position` with shared places counted once; beyond the ends it keeps its distance. */
    public place(position: number): number {
        if (this.shared.size === 0 || this.ids.length === 0) return position;
        const clamped = Math.min(Math.max(position, 0), this.ids.length - 1);
        const lower = Math.floor(clamped);
        let reached = lower - [...this.shared].filter((index) => index < lower).length;
        if (!this.shared.has(lower)) reached += clamped - lower;
        return reached + position - clamped;
    }

    /** How many cards toward the trailing edge the card at `index` stands at `position`. */
    public offset(index: number, position: number): number {
        if (this.place(index) === this.place(position)) return 0;
        return this.place(this.pager.placedIndex(index, position, this.ids.length)) - this.place(position);
    }

    /**
     * Where pages fade: the card at the position whole, and between two, the
     * one the strip moves toward fading in over the one it leaves, which stays
     * whole until halfway and then fades away under it.
     */
    public opacity(index: number, position: number, origin: number): number {
        const distance = Math.abs(this.offset(index, position));
        if (distance >= 1) return 0;
        return this.leaves(index, origin, position) ? Math.min(1, 2 * (1 - distance)) : 1 - distance;
    }

    /** The card the strip leaves beneath, the others above it, nearest on top. */
    public stacking(index: number, position: number, origin: number): number {
        if (this.leaves(index, origin, position)) return 0;
        return 2 - Math.abs(this.offset(index, position));
    }

    /** Whether the card at `index` shares its place with the shown Space's while the strip moves. */
    public yieldsPlace(index: number, selected: number): boolean {
        if (this.shared.size === 0 || selected < 0 || selected === index) return false;
        return this.place(index) === this.place(selected);
    }

    private leaves(index: number, origin: number, position: number): boolean {
        if (origin < 0) return this.offset(index, position) < 0;
        return this.place(index) === this.place(origin);
    }

    // #endregion
}
