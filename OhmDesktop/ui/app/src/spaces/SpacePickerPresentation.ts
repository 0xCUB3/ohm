import type { SpaceState } from "@ohm/contracts";

// #region Types

/** The first and last positions of a contiguous run of Spaces. */
export interface SpacePickerRun {
    readonly first: number;
    readonly last: number;
}

// #endregion

/** The profile runs drawn by the picker, as in the Mac's SpacePickerGroupOutline. */
export class SpacePickerPresentation {
    // #region Variables

    private readonly runs: readonly SpacePickerRun[];
    private readonly profiles: ReadonlyMap<string, string>;

    /** The order of the segments, cached with the group runs. */
    public readonly ids: readonly string[];

    /** Whether the order contains both a group and another run. */
    public readonly outlinesGroups: boolean;

    // #endregion

    // #region Constructors

    /** Builds the runs once for this order of Spaces. */
    public constructor(spaces: readonly SpaceState[]) {
        const at: SpacePickerRun[] = [];
        let first = 0;
        let runs = 0;
        let hasGroup = false;
        for (let index = 0; index < spaces.length; index++) {
            if (spaces[index].profileId === spaces[index + 1]?.profileId) continue;
            const run = { first, last: index };
            for (let member = first; member <= index; member++) at[member] = run;
            hasGroup ||= index > first;
            first = index + 1;
            runs++;
        }
        this.runs = at;
        this.ids = spaces.map((space) => space.id);
        this.outlinesGroups = hasGroup && runs > 1;
        this.profiles = new Map(spaces.map((space) => [space.id, space.profileId]));
    }

    // #endregion

    // #region Actions - Reading

    /** Gives the segment range wrapped at this position. */
    public at(index: number): SpacePickerRun {
        return this.runs[index];
    }

    /** Whether the segment belongs to a multi-Space run. */
    public isGrouped(index: number): boolean {
        const run = this.at(index);
        return run.first < run.last;
    }

    /** Whether the two Spaces browse with the same profile. */
    public sharesProfile(space: SpaceState, other: string): boolean {
        return space.profileId === this.profiles.get(other);
    }

    // #endregion
}
