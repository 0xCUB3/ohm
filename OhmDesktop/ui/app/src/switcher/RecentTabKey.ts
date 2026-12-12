import { SpecialKey } from "../core/SpecialKey";
import { RecentTabFinish } from "./RecentTabFinish";
import type { RecentTabPanel } from "./RecentTabPanel.svelte";
import { RecentTabStep } from "./RecentTabStep";

// #region Types

/** An action a special key takes while the recent-tab panel holds the keyboard. */
export interface RecentTabKeyAction {
    readonly commitsOnRelease: boolean;
    apply(panel: RecentTabPanel, event: KeyboardEvent): void;
}

// #endregion

/** Pairs each of the switcher's special keys with its action while the hold lasts. */
export class RecentTabKey {
    // #region Static Variables

    private static readonly all: readonly RecentTabKey[] = [
        new RecentTabKey(SpecialKey.escape, RecentTabFinish.cancel),
        new RecentTabKey(SpecialKey.returnKey, RecentTabFinish.commit),
        new RecentTabKey(SpecialKey.leftArrow, RecentTabStep.backward),
        new RecentTabKey(SpecialKey.upArrow, RecentTabStep.backward),
        new RecentTabKey(SpecialKey.rightArrow, RecentTabStep.forward),
        new RecentTabKey(SpecialKey.downArrow, RecentTabStep.forward),
        new RecentTabKey(SpecialKey.tab, RecentTabStep.tab),
    ];

    // #endregion

    // #region Variables

    private readonly key: SpecialKey;

    /** The behavior when this key is pressed. */
    public readonly action: RecentTabKeyAction;

    // #endregion

    // #region Constructors

    private constructor(key: SpecialKey, action: RecentTabKeyAction) {
        this.key = key;
        this.action = action;
    }

    // #endregion

    // #region Actions - Matching

    /** Finds the action the active key takes, if it is one of the switcher's special keys. */
    public static pressedBy(event: KeyboardEvent): RecentTabKeyAction | undefined {
        for (const binding of RecentTabKey.all) {
            if (binding.key.matches(event)) return binding.action;
        }
        return undefined;
    }

    // #endregion
}
