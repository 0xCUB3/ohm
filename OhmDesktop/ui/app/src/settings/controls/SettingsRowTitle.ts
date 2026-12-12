import { getContext, setContext } from "svelte";

/** The visible title that names a switch within the Mac's OhmSettingRow counterpart. */
export class SettingsRowTitle {
    // #region Static Variables

    private static readonly context = Symbol("Settings row title");

    // #endregion

    // #region Actions - Context

    /** Makes the row's title available to its controls. */
    public static provide(id: string): void {
        setContext(SettingsRowTitle.context, id);
    }

    /** Reads the nearest row's title ID when the control is in a row. */
    public static current(): string | undefined {
        return getContext(SettingsRowTitle.context);
    }

    // #endregion
}
