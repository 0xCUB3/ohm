import {
    type Intent,
    LimitPaletteSource,
    MovePaletteSection,
    type PalettePreferences,
    PalettePreferencesStatics,
    type PaletteSourceChoice,
    SetPaletteSourceOffered,
} from "@ohm/contracts";

import type { Session } from "../Session";

/**
 * The palette's sections, which the core leaves to the platform
 * (`SettingsSurface.paletteSections`), as the Mac's
 * BrowserPaletteResultsSettingsSection lists them: the kinds a person places
 * among the sections, in their order, each moved up or down by its arrows
 * (where the Mac drags), shown or not, and given how many rows it shows from
 * the numbers the core offers. Each edit is a core intent for that one kind,
 * so two quick edits never undo each other.
 */
export class PaletteSections {
    // #region Variables

    private readonly session: Session;

    /** The numbers of rows a section may be set to show, as the core offers them. */
    public readonly limits: readonly number[] = PalettePreferencesStatics.offeredLimits;

    /** What assistive technologies call the arrows that move a section up and down. */
    public readonly moveUpTitle = "Move Up";
    public readonly moveDownTitle = "Move Down";

    /** The kinds the person places among the sections, in their order. */
    public get choices(): readonly PaletteSourceChoice[] {
        return this.palette.sources.filter((choice) => choice.source.isArranged);
    }

    private get palette(): PalettePreferences {
        const preferences = this.session.state.workspaces.get(this.session.workspaceId)?.appPreferences;
        return preferences?.palette ?? PalettePreferencesStatics.default;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
    }

    // #endregion

    // #region Actions - Reading

    /** The most rows `choice` shows: the person's number, else its kind's own. */
    public limitOf(choice: PaletteSourceChoice): number {
        return choice.limit ?? choice.source.defaultLimit;
    }

    /** What the menu calls `limit` rows. */
    public limitTitle(limit: number): string {
        return `Up to ${limit}`;
    }

    /** What assistive technologies call `choice`'s menu of limits. */
    public limitLabel(choice: PaletteSourceChoice): string {
        return `${choice.source.title} limit`;
    }

    /** Whether `choice` can move `by` places, staying among the sections. */
    public canMove(choice: PaletteSourceChoice, by: number): boolean {
        const to = this.choices.indexOf(choice) + by;
        return to >= 0 && to < this.choices.length;
    }

    // #endregion

    // #region Actions - Editing

    /** Moves `choice` `by` places among the sections. */
    public move(choice: PaletteSourceChoice, by: number): void {
        const index = this.choices.indexOf(choice) + by;
        this.send(MovePaletteSection({ workspaceId: this.session.workspaceId, source: choice.source, index }));
    }

    /** Shows `choice`'s kind or not. */
    public offer(choice: PaletteSourceChoice, isOffered: boolean): void {
        this.send(SetPaletteSourceOffered({ workspaceId: this.session.workspaceId, source: choice.source, isOffered }));
    }

    /**
     * Has `choice` show the number of rows its menu picked; the menu goes back
     * to the number the core holds until the core's answer holds the new one.
     */
    public pickLimit(choice: PaletteSourceChoice, menu: HTMLSelectElement): void {
        const limit = Number(menu.value);
        menu.value = String(this.limitOf(choice));
        this.send(LimitPaletteSource({ workspaceId: this.session.workspaceId, source: choice.source, limit }));
    }

    private send(intent: Intent): void {
        void this.session.core.send(intent).catch(() => undefined);
    }

    // #endregion
}
