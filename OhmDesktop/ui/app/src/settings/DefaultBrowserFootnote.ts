import type { DefaultBrowserCheck } from "./DefaultBrowserCheck.svelte";
import type { SettingsRowFootnote } from "./SettingsControlView";

/**
 * Why the system could not say whether Ohm is the default browser, once
 * the check is done, which BrowserDefaultBrowserSection shows under its group.
 */
export class DefaultBrowserFootnote implements SettingsRowFootnote {
    // #region Variables

    private readonly check: DefaultBrowserCheck;

    public get text(): string | null {
        return this.check.detail;
    }

    // #endregion

    // #region Constructors

    public constructor(check: DefaultBrowserCheck) {
        this.check = check;
    }

    // #endregion
}
