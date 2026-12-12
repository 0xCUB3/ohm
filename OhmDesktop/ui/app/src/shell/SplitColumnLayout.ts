/** Widths and adjacent-pair movement, as in the Mac's BrowserSplitColumnLayout. */
export class SplitColumnLayout {
    // #region Static Variables

    /** The desktop card seam and inset between cards. */
    public static readonly gap = 11;
    /** A row clips when it cannot fit this floor for each card. */
    public static readonly minimum = 240;
    /** The width of the pointer target centred in the gap. */
    public static readonly handleHitWidth = 16;
    /** How far one keypress steps the divider. */
    public static readonly keyboardStep = 24;
    private static readonly tolerance = 0.0005;

    // #endregion

    // #region Actions - Widths

    /** The width left for the cards, after their gaps. */
    public static budget(rowWidth: number, count: number): number {
        return rowWidth - SplitColumnLayout.gap * Math.max(0, count - 1);
    }

    /** Allocates the row, giving each floored column its width before sharing what remains. */
    public static widths(rowWidth: number, shares: readonly number[]): readonly number[] {
        const count = shares.length;
        if (!count) return [];
        if (count === 1) return [rowWidth];
        const available = SplitColumnLayout.budget(rowWidth, count);
        const floor = SplitColumnLayout.minimum;
        if (available <= floor * count) return shares.map(() => floor);

        const widths = shares.map(() => 0);
        let flexible = widths.map((_, index) => index);
        let remaining = available;
        while (flexible.length > 0) {
            const total = flexible.reduce((sum, index) => sum + shares[index], 0);
            for (const index of flexible) {
                widths[index] = total ? (remaining * shares[index]) / total : remaining / flexible.length;
            }
            const floored = flexible.filter((index) => widths[index] < floor);
            if (floored.length === 0) break;
            for (const index of floored) {
                widths[index] = floor;
                remaining -= floor;
            }
            flexible = flexible.filter((index) => !floored.includes(index));
        }
        const residual = available - widths.reduce((sum, width) => sum + width, 0);
        const widest = widths.indexOf(Math.max(...widths));
        widths[widest] += residual;
        return widths;
    }

    /** Moves the boundary between two measured columns and holds every other width in place. */
    public static resize(widths: readonly number[], index: number, delta: number): readonly number[] {
        const floor = SplitColumnLayout.minimum;
        const pair = widths[index] + widths[index + 1];
        if (pair < 2 * floor) return widths;
        const leading = Math.min(Math.max(widths[index] + delta, floor), pair - floor);
        const next = [...widths];
        next[index] = leading;
        next[index + 1] = pair - leading;
        return next;
    }

    /** Gives a placeholder the fraction a joining member takes, in column order. */
    public static inserting(index: number, shares: readonly number[]): readonly number[] {
        if (shares.length === 0) return [0.5, 0.5];
        const newcomer = 1 / (shares.length + 1);
        const next = shares.map((share) => share * (1 - newcomer));
        next.splice(index, 0, newcomer);
        return next;
    }

    /** Whether two publications represent the same group members in the same order. */
    public static sameMembers(members: readonly string[], other: readonly string[]): boolean {
        return members.length === other.length && members.every((member, index) => member === other[index]);
    }

    /** Whether two positions differ enough to commit, as in BrowserSplitWidthTransaction. */
    public static sharesDiffer(shares: readonly number[], other: readonly number[]): boolean {
        return (
            shares.length !== other.length ||
            shares.some((share, index) => Math.abs(share - other[index]) >= SplitColumnLayout.tolerance)
        );
    }

    // #endregion
}
