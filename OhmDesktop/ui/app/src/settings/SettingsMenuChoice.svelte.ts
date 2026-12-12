import type { SettingsMenuControl, SettingsOption } from "@ohm/contracts";

import { SpecialKey } from "../core/SpecialKey";
import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
import { SettingsOptionLine } from "./SettingsOptionLine";
import type { SettingsPageModel } from "./SettingsPageModel.svelte";

/**
 * A row's menu of options as the core answers it (`SettingsMenuControl`),
 * as the Mac's pop-up button offers one: the option chosen now, which the
 * button always shows, and the menu of every option, which opens on the
 * window's one menu layer below the button's trailing edge, the chosen
 * option checked and the keys on it. Space, Return and the down arrow open
 * it from the button, and the focus comes back to the button as it closes.
 * Choosing another option commits what the core says choosing it commits; a
 * choice the core refuses leaves the button on the option it still has.
 */
export class SettingsMenuChoice {
    // #region Static Variables

    /** How far under the button the menu opens, as the pop-up's menu did. */
    private static readonly gap = 4;

    // #endregion

    // #region Variables

    private readonly page: SettingsPageModel;
    private readonly layer: MenuLayer;
    private open = $state(false);

    /** Whether the menu shows, which the button tells assistive technologies. */
    public get isOpen(): boolean {
        return this.open;
    }

    // #endregion

    // #region Constructors

    /** The menu of a row of `page`, which opens on the page's menu layer. */
    public constructor(page: SettingsPageModel) {
        this.page = page;
        this.layer = page.menus;
    }

    // #endregion

    // #region Actions - Menu

    /** The option `control` has chosen, which the button shows, or null where the core chose none. */
    public selectedIn(control: SettingsMenuControl): SettingsOption | null {
        return control.options.find((option) => option.isSelected) ?? null;
    }

    /** Opens `control`'s options below `button`, ending at its trailing edge, and answers once the menu has gone. */
    public async present(button: HTMLElement, control: SettingsMenuControl): Promise<void> {
        const bounds = button.getBoundingClientRect();
        const options = control.options;
        const lines = options.map((option) => new SettingsOptionLine(this, option));
        this.open = true;
        try {
            await this.layer.present(
                { clientX: bounds.right, clientY: bounds.bottom + SettingsMenuChoice.gap, endsAtPoint: true },
                lines,
                options.findIndex((option) => option.isSelected),
            );
        } finally {
            this.open = false;
        }
    }

    /** The down arrow on the button opens `control`'s menu, as Space and Return do by pressing it. */
    public press(event: KeyboardEvent & { currentTarget: HTMLElement }, control: SettingsMenuControl): void {
        if (!SpecialKey.downArrow.matches(event)) return;
        event.preventDefault();
        void this.present(event.currentTarget, control);
    }

    /** Commits choosing `option`, unless it is the one chosen already. */
    public choose(option: SettingsOption): void {
        if (!option.isSelected) this.page.commit(option.select);
    }

    // #endregion
}
