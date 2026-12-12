import { type BrandColor, SetAppearanceAccent, SettingsLabel, type SpaceState } from "@ohm/contracts";

import { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import type { Session } from "../Session";

/**
 * Whether tabs and the address field follow each Space's accent, and the
 * color they wear instead, as the Mac's `BrowserAppearanceAccentRow`: the
 * switch lets the accent follow the Space or takes the Space's own as the
 * custom one, and the color well picks another, showing the Space's accent
 * while it is hidden so the switch never moves it. Both send the core's
 * `SetAppearanceAccent`, which gives tabs and the address field one color.
 */
export class AppearanceAccent {
    // #region Variables

    private readonly session: Session;
    private readonly spaceOf: () => SpaceState;

    /** What assistive technologies call the color well, in the core's words. */
    public readonly wellLabel = SettingsLabel.customAccent.text;

    /** Whether tabs and the address field follow each Space's accent. */
    public get follows(): boolean {
        return this.session.appearance.customAccent === null;
    }

    /** The color the well shows: the custom accent, or the Space's own while it follows it. */
    public get wellColor(): string {
        return WindowAppearance.hexColor(this.session.appearance.customAccent ?? this.spaceAccent);
    }

    private get spaceAccent(): BrandColor {
        return this.spaceOf().settings.paint.primary;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, spaceOf: () => SpaceState) {
        this.session = session;
        this.spaceOf = spaceOf;
    }

    // #endregion

    // #region Actions - Accent

    /** Follows each Space's accent, or takes the shown Space's own as the custom one. */
    public follow(follows: boolean): void {
        this.send(follows ? null : this.spaceAccent);
    }

    /** Wears the color the well picked, written as `#rrggbb`. */
    public pick(hex: string): void {
        const color = WindowAppearance.parseHexColor(hex);
        if (color) this.send(color);
    }

    private send(value: BrandColor | null): void {
        void this.session.core.send(SetAppearanceAccent({ value })).catch(() => undefined);
    }

    // #endregion
}
