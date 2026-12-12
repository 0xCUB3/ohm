import type { SettingsOption, SettingsSegmentedControl } from "@ohm/contracts";

import type { Choice } from "./controls";
import type { SettingsPageModel } from "./SettingsPageModel.svelte";

/**
 * A row's few options shown side by side as the core answers them
 * (`SettingsSegmentedControl`), as the Mac's segmented pickers offer them:
 * the option chosen now, which shows chosen, and each option by its title.
 * Choosing another option commits what the core says choosing it commits; a
 * choice the core refuses leaves the row on the option it still has.
 */
export class SettingsSegmentedChoice {
    // #region Variables

    private readonly page: SettingsPageModel;

    // #endregion

    // #region Constructors

    /** The choice of a row of `page`, whose commits go to the page. */
    public constructor(page: SettingsPageModel) {
        this.page = page;
    }

    // #endregion

    // #region Actions - Choosing

    /** `control`'s options, each by its title. */
    public choicesIn(control: SettingsSegmentedControl): readonly Choice<SettingsOption | null>[] {
        return control.options.map((option) => ({ value: option, label: option.title }));
    }

    /** The option `control` has chosen, or null where the core chose none. */
    public selectedIn(control: SettingsSegmentedControl): SettingsOption | null {
        return control.options.find((option) => option.isSelected) ?? null;
    }

    /** Commits choosing `option`, unless it is the one chosen already. */
    public choose(option: SettingsOption | null): void {
        if (option && !option.isSelected) this.page.commit(option.select);
    }

    // #endregion
}
