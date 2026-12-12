import {
    AddressBarPlacement,
    AppearanceMode,
    AppearanceNumber,
    AppearanceSwitch,
    type DeviceAppearanceSeed,
    PinLayout,
    SelectedTabStyle,
    SidebarSpacing,
    SpaceIconDisplay,
    SpaceIconSizing,
} from "@ohm/contracts";

import { WindowAppearance } from "./WindowAppearance.svelte";

/**
 * One legacy `ohm.appearance.*` `localStorage` entry the desktop interface
 * kept before the core owned device appearance: its key, how its stored text
 * converts into the core's units, and where its value goes in a
 * `DeviceAppearanceSeed`.
 */
export class LegacyAppearanceKey {
    // #region Static Variables

    private static readonly prefix = "ohm.appearance.";
    private static readonly truePattern = /^true$/;
    private static readonly falsePattern = /^false$/;

    public static readonly mode = new LegacyAppearanceKey("mode", (text, seed) => ({
        ...seed,
        mode: AppearanceMode.named(text) ?? AppearanceMode.system,
    }));

    public static readonly chromeAccent = new LegacyAppearanceKey("chrome-accent", (text, seed) => {
        const color = WindowAppearance.parseHexColor(text);
        return {
            ...seed,
            tabs: { ...seed.tabs, color },
            address: { ...seed.address, color },
        };
    });

    public static readonly sidebarOnRight = new LegacyAppearanceKey("sidebar-on-right", (text, seed) => ({
        ...seed,
        sidebarOnRight: LegacyAppearanceKey.parseBoolean(text, AppearanceSwitch.sidebarOnRight.standard),
    }));

    public static readonly addressBarPlacement = new LegacyAppearanceKey("address-bar-placement", (text, seed) => ({
        ...seed,
        addressBarPlacement: AddressBarPlacement.named(text) ?? AddressBarPlacement.sidebar,
    }));

    public static readonly animateCommandPalette = new LegacyAppearanceKey("animate-command-palette", (text, seed) => ({
        ...seed,
        address: {
            ...seed.address,
            animatesIntoCommandPalette: LegacyAppearanceKey.parseBoolean(
                text,
                AppearanceSwitch.animatesIntoCommandPalette.standard,
            ),
        },
    }));

    public static readonly windowBorderWidth = new LegacyAppearanceKey("window-border-width", (text, seed) => ({
        ...seed,
        windowBorderWidth: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.windowBorderWidth.standard),
    }));

    public static readonly spaceIcons = new LegacyAppearanceKey("space-icons", (text, seed) => ({
        ...seed,
        spaceIcons: SpaceIconDisplay.named(text) ?? null,
    }));

    public static readonly spaceIconSizing = new LegacyAppearanceKey("spaceIconSizing", (text, seed) => ({
        ...seed,
        spaceIconSizing: SpaceIconSizing.named(text) ?? SpaceIconSizing.automatic,
    }));

    public static readonly spaceIconScale = new LegacyAppearanceKey("spaceIconScale", (text, seed) => ({
        ...seed,
        spaceIconScale: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.spaceIconScale.standard),
    }));

    public static readonly darkSpaceDimming = new LegacyAppearanceKey("dark-space-dimming", (text, seed) => ({
        ...seed,
        darkSpaceDimming: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.darkSpaceDimming.standard, 100),
    }));

    public static readonly sidebarSlideLength = new LegacyAppearanceKey("sidebar-slide-length", (text, seed) => ({
        ...seed,
        sidebarSlideLength: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.sidebarSlideLength.standard),
    }));

    public static readonly sidebarFullscreenReveal = new LegacyAppearanceKey(
        "sidebar-fullscreen-reveal",
        (text, seed) => ({
            ...seed,
            revealsSidebarInFullScreen: LegacyAppearanceKey.parseBoolean(
                text,
                AppearanceSwitch.revealsSidebarInFullScreen.standard,
            ),
        }),
    );

    public static readonly sidebarRevealWidth = new LegacyAppearanceKey("sidebar-reveal-width", (text, seed) => ({
        ...seed,
        sidebarRevealWidth: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.sidebarRevealWidth.standard),
    }));

    public static readonly sidebarRevealDelay = new LegacyAppearanceKey("sidebar-reveal-delay", (text, seed) => ({
        ...seed,
        sidebarRevealDelay: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.sidebarRevealDelay.standard),
    }));

    public static readonly animateSpacePages = new LegacyAppearanceKey("animate-space-pages", (text, seed) => ({
        ...seed,
        animatesSpacePages: LegacyAppearanceKey.parseBoolean(text, AppearanceSwitch.animatesSpacePages.standard),
    }));

    public static readonly selectedTabPaper = new LegacyAppearanceKey("selected-tab-paper", (text, seed) => ({
        ...seed,
        tabs: {
            ...seed.tabs,
            selectedTabStyle: LegacyAppearanceKey.parseBoolean(text, true)
                ? SelectedTabStyle.white
                : SelectedTabStyle.material,
        },
    }));

    public static readonly selectedTabPaperOpacity = new LegacyAppearanceKey(
        "selected-tab-paper-opacity",
        (text, seed) => ({
            ...seed,
            tabs: {
                ...seed.tabs,
                selectedTabOpacity: LegacyAppearanceKey.parseNumber(
                    text,
                    AppearanceNumber.selectedTabOpacity.standard,
                    100,
                ),
            },
        }),
    );

    public static readonly tintSelectedPins = new LegacyAppearanceKey("tint-selected-pins", (text, seed) => ({
        ...seed,
        tabs: {
            ...seed.tabs,
            tintsSelectedPins: LegacyAppearanceKey.parseBoolean(text, AppearanceSwitch.tintsSelectedPins.standard),
        },
    }));

    public static readonly websitePinColors = new LegacyAppearanceKey("website-pin-colors", (text, seed) => ({
        ...seed,
        tabs: {
            ...seed.tabs,
            usesWebsitePinColor: LegacyAppearanceKey.parseBoolean(text, AppearanceSwitch.usesWebsitePinColor.standard),
        },
    }));

    public static readonly dimUnloadedTabs = new LegacyAppearanceKey("dim-unloaded-tabs", (text, seed) => ({
        ...seed,
        tabs: {
            ...seed.tabs,
            dimsUnloadedTabs: LegacyAppearanceKey.parseBoolean(text, AppearanceSwitch.dimsUnloadedTabs.standard),
        },
    }));

    public static readonly tabSize = new LegacyAppearanceKey("tab-size", (text, seed) => ({
        ...seed,
        tabSize: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.tabSize.standard, 100),
    }));

    public static readonly pinColumns = new LegacyAppearanceKey("pin-columns", (text, seed) => {
        const columns = Math.round(Math.min(6, Math.max(0, LegacyAppearanceKey.parseNumber(text, 0))));
        const pinLayout = PinLayout.all.find((layout) => layout.preferredColumns === columns) ?? PinLayout.balanced;
        return { ...seed, pinLayout };
    });

    public static readonly pinsFillRow = new LegacyAppearanceKey("pins-fill-row", (text, seed) => ({
        ...seed,
        pinsFillRow: LegacyAppearanceKey.parseBoolean(text, AppearanceSwitch.pinsFillRow.standard),
    }));

    public static readonly sidebarSpacing = new LegacyAppearanceKey("sidebar-spacing", (text, seed) => {
        const factor = Math.round(Math.min(1.5, Math.max(0, LegacyAppearanceKey.parseNumber(text, 1))) / 0.5) * 0.5;
        const sidebarSpacing =
            SidebarSpacing.all.find((spacing) => spacing.factor === factor) ?? SidebarSpacing.standard;
        return { ...seed, sidebarSpacing };
    });

    public static readonly previewTabs = new LegacyAppearanceKey("hover-preview.tabs", (text, seed) => ({
        ...seed,
        previewsTabsOnHover: LegacyAppearanceKey.parseBoolean(text, AppearanceSwitch.previewsTabsOnHover.standard),
    }));

    public static readonly previewFolders = new LegacyAppearanceKey("hover-preview.folders", (text, seed) => ({
        ...seed,
        previewsFoldersOnHover: LegacyAppearanceKey.parseBoolean(
            text,
            AppearanceSwitch.previewsFoldersOnHover.standard,
        ),
    }));

    public static readonly peekOpenDuration = new LegacyAppearanceKey("peek-open-duration", (text, seed) => ({
        ...seed,
        peekOpenLength: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.peekOpenLength.standard),
    }));

    public static readonly peekSize = new LegacyAppearanceKey("peek-size", (text, seed) => ({
        ...seed,
        peekSize: LegacyAppearanceKey.parseNumber(text, AppearanceNumber.peekSize.standard, 100),
    }));

    public static readonly all: readonly LegacyAppearanceKey[] = [
        LegacyAppearanceKey.mode,
        LegacyAppearanceKey.chromeAccent,
        LegacyAppearanceKey.sidebarOnRight,
        LegacyAppearanceKey.addressBarPlacement,
        LegacyAppearanceKey.animateCommandPalette,
        LegacyAppearanceKey.windowBorderWidth,
        LegacyAppearanceKey.spaceIcons,
        LegacyAppearanceKey.spaceIconSizing,
        LegacyAppearanceKey.spaceIconScale,
        LegacyAppearanceKey.darkSpaceDimming,
        LegacyAppearanceKey.sidebarSlideLength,
        LegacyAppearanceKey.sidebarFullscreenReveal,
        LegacyAppearanceKey.sidebarRevealWidth,
        LegacyAppearanceKey.sidebarRevealDelay,
        LegacyAppearanceKey.animateSpacePages,
        LegacyAppearanceKey.selectedTabPaper,
        LegacyAppearanceKey.selectedTabPaperOpacity,
        LegacyAppearanceKey.tintSelectedPins,
        LegacyAppearanceKey.websitePinColors,
        LegacyAppearanceKey.dimUnloadedTabs,
        LegacyAppearanceKey.tabSize,
        LegacyAppearanceKey.pinColumns,
        LegacyAppearanceKey.pinsFillRow,
        LegacyAppearanceKey.sidebarSpacing,
        LegacyAppearanceKey.previewTabs,
        LegacyAppearanceKey.previewFolders,
        LegacyAppearanceKey.peekOpenDuration,
        LegacyAppearanceKey.peekSize,
    ];

    // #endregion

    // #region Variables

    public readonly name: string;
    public readonly key: string;
    private readonly applyValue: (text: string, seed: DeviceAppearanceSeed) => DeviceAppearanceSeed;

    // #endregion

    // #region Constructors

    private constructor(name: string, applyValue: (text: string, seed: DeviceAppearanceSeed) => DeviceAppearanceSeed) {
        this.name = name;
        this.key = LegacyAppearanceKey.prefix + name;
        this.applyValue = applyValue;
    }

    // #endregion

    // #region Actions - Lookup

    public static named(name: string): LegacyAppearanceKey | undefined {
        return LegacyAppearanceKey.all.find((entry) => entry.name === name);
    }

    // #endregion

    // #region Actions - Reading

    /** Applies the stored text for this key to `seed`, returning the updated seed. */
    public apply(text: string, seed: DeviceAppearanceSeed): DeviceAppearanceSeed {
        return this.applyValue(text, seed);
    }

    private static parseBoolean(text: string, fallback: boolean): boolean {
        if (LegacyAppearanceKey.truePattern.test(text)) return true;
        if (LegacyAppearanceKey.falsePattern.test(text)) return false;
        return fallback;
    }

    private static parseNumber(text: string, fallback: number, divisor = 1): number {
        const trimmed = text.trim();
        if (trimmed.length === 0) return fallback;
        const parsed = Number(trimmed);
        return Number.isFinite(parsed) ? parsed / divisor : fallback;
    }

    // #endregion
}
