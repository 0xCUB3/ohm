import { SetCustomFilters, SettingsLabel, ShortcutModifiers } from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { ShortcutKeys } from "../core/ShortcutKeys";
import type { Session } from "../Session";

/**
 * The person's own filter rules editor, with Revert and Save, as the Mac's
 * BrowserCustomFiltersSettingsSection presents it (`SettingsSurface.customFilters`).
 */
export class CustomFiltersModel {
    // #region Static Variables

    private static readonly saveShortcut = new ShortcutKeys({
        key: "s",
        isSpecialKey: false,
        modifiers: ShortcutModifiers.Command,
    });

    // #endregion

    // #region Variables

    private readonly session: Session;
    private draft = $state<string | null>(null);

    /** Verbatim example filter rules shown while the editor is empty. */
    public readonly placeholder = "example.com##.banner\n||ads.example.com^";

    /** Button title that discards unsaved filter edits. */
    public readonly revertTitle = SettingsLabel.revert.text;

    /** Button title that commits filter edits to the core. */
    public readonly saveTitle = SettingsLabel.save.text;

    /** Validation error shown when the filters exceed the core's size limit, or null. */
    public saveError = $state<string | null>(null);

    /** The text shown in the editor: unsaved draft if edited, otherwise the core's saved filters. */
    public get text(): string {
        return this.draft ?? this.saved;
    }

    /** Whether the editor has unsaved changes. */
    public get isDirty(): boolean {
        return this.draft !== null;
    }

    private get saved(): string {
        return this.session.state.filterLists?.customFilters ?? "";
    }

    // #endregion

    // #region Constructors

    /** Creates the custom filters editor model for `session`. */
    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Editing

    /** Records an edit to the filter text, clearing the draft when it matches the saved value. */
    public edit(value: string): void {
        this.draft = value === this.saved ? null : value;
    }

    /** Discards unsaved edits and any save error. */
    public revert(): void {
        this.draft = null;
        this.saveError = null;
    }

    /** Saves on Ctrl+S while leaving Return as a newline. */
    public onKeyDown(event: KeyboardEvent): void {
        if (!CustomFiltersModel.saveShortcut.matches(event)) return;
        event.preventDefault();
        void this.save();
    }

    /** Sends the current draft filters to the core. */
    public async save(): Promise<void> {
        if (this.draft === null) return;
        const text = this.draft;
        try {
            await this.session.core.send(SetCustomFilters({ text }));
            // Typing while the save was on its way stays a draft of its own.
            if (this.draft === text) this.draft = null;
            this.saveError = null;
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            this.saveError = SettingsLabel.customFiltersTooLarge.text;
        }
    }

    // #endregion
}
