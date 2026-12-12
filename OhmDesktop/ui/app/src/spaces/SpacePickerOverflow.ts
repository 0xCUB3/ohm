import { AdjacentDirection, SpacePickerLabel } from "@ohm/contracts";

import type { PickerEdges } from "./SpacePickerTrack";

/** The two ways to reveal a Space just outside the picker's scroll lane. */
export class SpacePickerOverflow {
    // #region Static Variables

    /** Scrolls to the Space beyond the leading edge. */
    public static readonly previous = new SpacePickerOverflow(
        AdjacentDirection.previous,
        SpacePickerLabel.showPreviousSpaces,
        "chevron.backward",
    );

    /** Scrolls to the Space beyond the trailing edge. */
    public static readonly next = new SpacePickerOverflow(
        AdjacentDirection.next,
        SpacePickerLabel.showNextSpaces,
        "chevron.forward",
    );

    /** The overflow controls in the order they occur in the lane. */
    public static readonly all = [SpacePickerOverflow.previous, SpacePickerOverflow.next] as const;

    // #endregion

    // #region Variables

    /** The control's accessible title. */
    public readonly label: SpacePickerLabel;

    /** The direction glyph drawn in its button. */
    public readonly symbol: string;

    private readonly direction: AdjacentDirection;

    // #endregion

    // #region Constructors

    private constructor(direction: AdjacentDirection, label: SpacePickerLabel, symbol: string) {
        this.direction = direction;
        this.label = label;
        this.symbol = symbol;
    }

    // #endregion

    // #region Actions - Revealing

    /** Locates an overflow direction by the core's name for the direction. */
    public static named(name: string): SpacePickerOverflow | undefined {
        return SpacePickerOverflow.all.find((edge) => edge.direction.name === name);
    }

    /** The segment this button can reveal, if any. */
    public target(edges: PickerEdges): number | null {
        return this.direction.step > 0 ? edges.next : edges.previous;
    }

    /** The scroll position at which the segment first fits the lane. */
    public goal(start: number, segmentWidth: number, laneWidth: number): number {
        return this.direction.step > 0 ? start : start + segmentWidth - laneWidth;
    }

    // #endregion
}
