import type { ShownCards, WindowState } from "@ohm/contracts";

/** The published members and settled proportions the window shows in a Space. */
export class SpaceCards {
    // #region Variables

    /** Each tab in column order. */
    public readonly tabIds: readonly string[];
    /** The shown split, or null for a lone tab. */
    public readonly groupId: string | null;
    /** The core's settled shares, empty outside a split. */
    public readonly shares: readonly number[];

    // #endregion

    // #region Constructors

    /** Draws the shown cards, falling back to a lone tab while its cards are pending. */
    public constructor(cards: ShownCards | undefined, shown: string | null) {
        this.tabIds = cards && cards.tabIds.length > 0 ? cards.tabIds : shown ? [shown] : [];
        this.groupId = cards?.splitGroupId ?? null;
        this.shares = cards?.columnShares ?? [];
    }

    // #endregion

    // #region Actions - Lookup

    /** Reads the cards published for a window and Space. */
    public static inSpace(window: WindowState | undefined, spaceId: string, shown: string | null): SpaceCards {
        return new SpaceCards(
            window?.cards.find((entry) => entry.spaceId === spaceId),
            shown,
        );
    }

    // #endregion
}
