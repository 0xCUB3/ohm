import {
    AppearanceNumber,
    type BrandColor,
    DesignLayout,
    type DeviceAppearance,
    type SpaceState,
} from "@ohm/contracts";
import { brand } from "@ohm/design";

import { BrandColorStyle } from "../appearance/BrandColorStyle";
import type { Session } from "../Session";
import { SidebarTreatments } from "../shell/SidebarTreatments";

// #region Types

/** A pinned tile the preview shows, in its site's color. */
interface PreviewPin {
    readonly symbol: string;
    readonly accent: string;
    readonly selected: boolean;
    readonly unloaded: boolean;
}

// #endregion

/**
 * The window Appearance changes, drawn small above its choices, as the Mac's
 * BrowserLookAndFeelPreview and BrowserLookAndFeelSidebarCrop draw it
 * (`SettingsSurface.lookAndFeelPreview`): the window's Space and border, and
 * a sidebar with its address field, pins, a folder and a group, drawn with
 * the live sidebar's own classes and the window's treatments, so every
 * choice reaches it as it reaches the window. The pins, folder and group are
 * samples, as the Mac's preview's are.
 */
export class LookAndFeelPreview {
    // #region Static Variables

    /** The sample folder's and group's colors, Ohm's sky and sage. */
    public static readonly folderColor = LookAndFeelPreview.color(brand.sky);
    public static readonly groupColor = LookAndFeelPreview.color(brand.sage);

    /** The sample pins, the first the one the window shows and the last holding no page. */
    public static readonly pins: readonly PreviewPin[] = [
        { symbol: "globe", accent: "rgb(66 133 244)", selected: true, unloaded: false },
        { symbol: "sparkles", accent: "rgb(234 122 58)", selected: false, unloaded: false },
        { symbol: "star.fill", accent: "rgb(74 166 112)", selected: false, unloaded: false },
        { symbol: "bookmark.fill", accent: "rgb(148 112 224)", selected: false, unloaded: true },
    ];

    /** The sample address, its site over its path. */
    public static readonly site = "ohm.invalid";
    public static readonly path = "/guides/spaces";

    /** The sample folder's, group's and tabs' titles. */
    public static readonly folderTitle = "Reading";
    public static readonly groupTitle = "Research";
    public static readonly selectedTabTitle = "Design Guide";
    public static readonly unloadedTabTitle = "Release Notes";

    /** The preview's height, in pixels. */
    public static readonly height = DesignLayout.settingsPreviewHeight.points;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly spaceOf: () => SpaceState;

    /** The window's treatments, which the preview wears as the window does. */
    public readonly treatments: SidebarTreatments;

    /** The preview's width, as the page lays it out. */
    public width = $state(0);

    /** The sidebar's natural content height before fitting it into the crop. */
    public sidebarHeight = $state(0);

    public get scale(): number {
        return this.sidebarHeight > LookAndFeelPreview.height ? LookAndFeelPreview.height / this.sidebarHeight : 1;
    }

    public get cropWidth(): number {
        return this.width / this.scale;
    }

    public get cropHeight(): number {
        return LookAndFeelPreview.height / this.scale;
    }

    public get sidebarWidth(): number {
        return Math.min(
            DesignLayout.sidebarIdealWidth.points,
            Math.max(0, this.cropWidth - DesignLayout.settingsPreviewPageMinimum.points),
        );
    }

    public get onRight(): boolean {
        return this.appearance.sidebarOnRight;
    }

    /** The Space the preview shows: the one the window shows. */
    public get space(): SpaceState {
        const window = this.session.state.windows.get(this.session.windowId);
        const shown = window ? this.session.state.space(this.session.workspaceId, window.shownSpaceId) : undefined;
        return shown ?? this.spaceOf();
    }

    /** The Spaces of the window's workspace, which the banner fades between. */
    public get spaces(): readonly SpaceState[] {
        return [this.space];
    }

    /** The session's Space paints, which the banner draws with. */
    public get paints(): Session["paints"] {
        return this.session.paints;
    }

    /** The classes the preview's window wears: its Space's tone, its selection style and its treatments. */
    public get classes(): Record<string, boolean> {
        const { tabs, sidebarOnRight, addressBarPlacement } = this.appearance;
        return {
            "reads-light": this.session.paints.toneOf(this.space).readsLight,
            "reads-dark": !this.session.paints.toneOf(this.space).readsLight,
            "paper-selection": tabs.selectedTabStyle.liesOnPaper,
            "tint-selected-pins": tabs.tintsSelectedPins,
            "dim-unloaded": tabs.dimsUnloadedTabs,
            "sidebar-right": sidebarOnRight,
            "top-address": addressBarPlacement.showsBarInPageCards,
            ...this.treatments.classes,
        };
    }

    /** The accent tabs and the address field wear: the device's, else the Space's. */
    public get accent(): string {
        const custom = this.session.appearance.customAccent;
        return BrandColorStyle.css(custom ?? this.space.settings.paint.primary);
    }

    /** Whether the address field stands in the sidebar rather than over the page. */
    public get addressInSidebar(): boolean {
        return !this.appearance.addressBarPlacement.showsBarInPageCards;
    }

    /** The sample path where the address display shows one. */
    public get shownPath(): string | null {
        return this.appearance.address.display.showsPath ? LookAndFeelPreview.path : null;
    }

    /** Whether the path stands beside the site rather than under it. */
    public get inlinesPath(): boolean {
        return !this.appearance.address.display.stacksPath;
    }

    /** The window's border and the gap to the page, in pixels. */
    public get windowInset(): number {
        const border = this.appearance.windowBorderWidth;
        return border + (border * 1.5) / AppearanceNumber.windowBorderWidth.standard;
    }

    /** The page card's corner, as the window rounds it. */
    public get pageCorner(): number {
        if (this.appearance.isBorderless) return 0;
        return Math.max(0, 16 - this.appearance.windowBorderWidth);
    }

    /** The size the sidebar's contents are drawn at. */
    public get tabScale(): number {
        return this.appearance.tabSize;
    }

    public get tabContentScale(): number {
        return this.appearance.tabContentScale;
    }

    public get pinSpacing(): number {
        return this.appearance.pinSpacing;
    }

    public get sidebarSpacing(): number {
        return this.appearance.sidebarSpacing.factor;
    }

    public get selectedPaperOpacity(): number {
        return this.appearance.tabs.selectedTabOpacity;
    }

    private get appearance(): DeviceAppearance {
        return this.session.appearance.current;
    }

    // #endregion

    // #region Constructors

    /** The preview of the window open over `session`, whose Settings shows the Space `spaceOf` answers. */
    public constructor(session: Session, spaceOf: () => SpaceState) {
        this.session = session;
        this.spaceOf = spaceOf;
        this.treatments = new SidebarTreatments(session.appearance);
    }

    // #endregion

    // #region Actions - Colors

    /** A brand color's channels as a `BrandColor`. */
    private static color(channels: readonly number[]): BrandColor {
        const [red = 0, green = 0, blue = 0] = channels;
        return { red: red / 255, green: green / 255, blue: blue / 255, alpha: 1 };
    }

    /** The color a sample pin's ring and fill wear: its site's, or the accent where pins don't take their site's. */
    public pinAccent(pin: PreviewPin): string {
        return this.appearance.tabs.usesWebsitePinColor ? pin.accent : "var(--chrome-accent)";
    }

    /** `color` as CSS. */
    public css(color: BrandColor): string {
        return BrandColorStyle.css(color);
    }

    // #endregion
}
