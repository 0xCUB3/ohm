import type { DeviceAppearance } from "@ohm/contracts";

import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";

/**
 * The device's appearance choices that dress the window's tabs, folders,
 * groups and address field, as the window's stylesheet draws them: the
 * borders, outline, pinned fill, selection glow and hover tint the Mac's
 * BrowserTabAppearanceSurface lays on a tab or pin; the highlights, borders,
 * tinted titles, counts and plain icons of BrowserFolderSectionSurface and
 * BrowserFolderKind; and the address field's fill, border and display, the
 * palette's accent while editing and its tinted selection, as
 * BrowserSidebarAddressFieldSurface and BrowserCommandPaletteRowSurface draw
 * them. Each choice becomes a class or a number on the window, so the rows
 * themselves read nothing.
 */
export class SidebarTreatments {
    // #region Variables

    private readonly appearance: WindowAppearance;

    /** The classes the window wears for the choices that turn something on. */
    public get classes(): Record<string, boolean> {
        const { tabs, address, folders, groups } = this.current;
        return {
            "borders-pins": tabs.borders.bordersPins,
            "borders-every-tab": tabs.borders.bordersEveryTab,
            "outlines-selected-tabs": tabs.outlinesSelectedTabs,
            "glows-selection": tabs.pinGlow > 0,
            "tints-hover": tabs.hoverFill > 0,
            "folders-always-visible": folders.alwaysVisible,
            "folders-show-borders": folders.showsBorders,
            "folders-show-counts": folders.showsTabCounts,
            "folders-tint-title": folders.tintsTitle,
            "folders-icon-only": folders.iconOnly,
            "groups-always-visible": groups.alwaysVisible,
            "groups-show-borders": groups.showsBorders,
            "groups-show-counts": groups.showsTabCounts,
            "groups-tint-title": groups.tintsTitle,
            "address-accent-editing": address.usesAccentWhenEditing,
            "palette-space-accent": address.tintsPaletteWithSpaceAccent,
        };
    }

    /** How strongly a pin at rest wears its accent, from none to full. */
    public get pinFill(): number {
        return SidebarTreatments.intensity(this.current.tabs.pinFill);
    }

    /** How strongly a selected tab or pin glows in its accent. */
    public get pinGlow(): number {
        return SidebarTreatments.intensity(this.current.tabs.pinGlow);
    }

    /** How much of the accent a hovered tab's tint holds, from the neutral hover to the accent. */
    public get hoverFill(): number {
        return SidebarTreatments.intensity(this.current.tabs.hoverFill);
    }

    /** How strongly the address field is filled with its accent. */
    public get addressFill(): number {
        return SidebarTreatments.intensity(this.current.address.fill);
    }

    /** How strongly the address field's edge wears its accent. */
    public get addressBorder(): number {
        return SidebarTreatments.intensity(this.current.address.border);
    }

    private get current(): DeviceAppearance {
        return this.appearance.current;
    }

    // #endregion

    // #region Constructors

    /** The treatments of the device's `appearance`, followed as the core publishes it. */
    public constructor(appearance: WindowAppearance) {
        this.appearance = appearance;
    }

    // #endregion

    // #region Actions - Reading

    /** `value` held to the unit range, or none where it is not a number, as the Mac's `BrowserTabAppearance.intensity`. */
    private static intensity(value: number): number {
        return Number.isFinite(value) ? Math.min(Math.max(value, 0), 1) : 0;
    }

    // #endregion
}
