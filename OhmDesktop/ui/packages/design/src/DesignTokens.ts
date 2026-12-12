import {
    AppearanceNumber,
    DesignBrandPalette,
    DesignBrandTheme,
    DesignGlyph,
    DesignLayout,
    DesignMotion,
    DesignOpacity,
    DesignRadius,
    type DesignRgb,
    DesignSpacing,
    DesignTypography,
    StatusTone,
} from "@ohm/contracts";

import { DesktopTypography } from "./DesktopTypography";
import { type MotionEaseKeyword, MotionEaseName } from "./MotionEaseName";
import type { Spring } from "./SpringMotion";

// #region Types

/** An 8-bit sRGB color tuple `[red, green, blue]`. */
export type RgbChannels = readonly [number, number, number];

/** A light and dark pair of 8-bit sRGB color tuples. */
export interface ColorPair {
    readonly light: RgbChannels;
    readonly dark: RgbChannels;
}

/** A timed easing transition in seconds. */
export interface EasedMotion {
    readonly duration: number;
    readonly ease: MotionEaseKeyword;
}

/** A spring transition that waits `delay` seconds before starting. */
export interface DelayedSpring extends Spring {
    readonly delay: number;
}

/** Corner radii exported by `@ohm/design`. */
export interface RadiusTokens {
    readonly compact: number;
    readonly control: number;
    readonly card: number;
    readonly panel: number;
    readonly band: number;
}

/** Spacing scale exported by `@ohm/design`. */
export interface SpacingTokens {
    readonly extraExtraSmall: number;
    readonly extraSmall: number;
    readonly small: number;
    readonly medium: number;
    readonly large: number;
    readonly extraLarge: number;
    readonly extraExtraLarge: number;
    readonly section: number;
    readonly screen: number;
}

/** Opacity roles exported by `@ohm/design`. */
export interface OpacityTokens {
    readonly brandHairline: number;
    readonly dropIndicator: number;
    readonly hover: number;
    readonly selection: number;
    readonly selectionBorder: number;
    readonly selectionShadow: number;
    readonly chromeSurface: number;
    readonly border: number;
    readonly darkSelectionLift: number;
    readonly darkSelectionBorder: number;
    readonly disabled: number;
    readonly unfocusedChrome: number;
    readonly controlShadow: number;
    readonly statusFill: number;
}

/** Layout geometry exported by `@ohm/design`. */
export interface LayoutTokens {
    readonly hairline: number;
    readonly focusRing: number;
    readonly pinnedAccentBorderWidth: number;
    readonly sidebarRowHeight: number;
}

/** Brand palette colors exported by `@ohm/design`. */
export interface BrandPaletteTokens {
    readonly ink: RgbChannels;
    readonly slate: RgbChannels;
    readonly cinder: RgbChannels;
    readonly charcoal: RgbChannels;
    readonly cream: RgbChannels;
    readonly paper: RgbChannels;
    readonly parchment: RgbChannels;
    readonly hairline: RgbChannels;
    readonly ohmBlue: RgbChannels;
    readonly butter: RgbChannels;
    readonly coral: RgbChannels;
    readonly sky: RgbChannels;
    readonly sage: RgbChannels;
    readonly gold: RgbChannels;
}

/** Scheme-aware brand theme roles exported by `@ohm/design`. */
export interface BrandThemeTokens {
    readonly accent: ColorPair;
    readonly accentText: ColorPair;
    readonly action: ColorPair;
    readonly canvas: ColorPair;
    readonly surface: ColorPair;
    readonly label: ColorPair;
    readonly flyout: ColorPair;
    readonly qrSurface: ColorPair;
    readonly qrInk: ColorPair;
    readonly textDisplay: ColorPair;
    readonly textSecondary: ColorPair;
}

/** Scheme-aware status colors exported by `@ohm/design`. */
export interface StatusTokens {
    readonly danger: ColorPair;
    readonly warning: ColorPair;
    readonly success: ColorPair;
}

/** Typography font stacks and shared display measures exported by `@ohm/design`. */
export interface TypographyTokens {
    readonly system: string;
    readonly display: string;
    readonly displayWeight: number;
    readonly displayPageSize: number;
    readonly displaySectionSize: number;
    readonly roles: readonly DesktopTypography[];
}

/** Motion springs and timed curves exported by `@ohm/design`. */
export interface MotionTokens {
    readonly press: EasedMotion;
    readonly surface: EasedMotion;
    readonly sidebarScrollBubble: EasedMotion;
    readonly hover: EasedMotion;
    readonly selection: EasedMotion;
    readonly colorPop: Spring;
    readonly step: Spring;
    readonly collection: Spring;
    readonly dragPreview: Spring;
    readonly dragSource: Spring;
    readonly navigation: Spring;
    readonly chrome: Spring;
    readonly sidebarMorph: Spring;
    readonly floatingPane: Spring;
    readonly sidebarDrawer: Spring;
    readonly sidebarDockApproach: Spring;
    readonly sidebarDockAttachment: Spring;
    readonly sidebarReveal: Spring;
    readonly sidebarRetreat: Spring;
    readonly spaceShortcutSidebarHold: number;
    readonly sidebarRevealZonePreview: EasedMotion & { readonly delay: number };
    readonly tabPreview: Spring;
    readonly toolbar: Spring;
    readonly feedbackPresentation: Spring;
    readonly dismissal: EasedMotion;
    readonly disclosure: Spring;
    readonly spaceSwipe: Spring;
    readonly spacePager: {
        readonly duration: number;
        readonly firstControlX: number;
        readonly firstControlY: number;
        readonly secondControlX: number;
        readonly secondControlY: number;
    };
    readonly scrollAlignment: Spring;
    readonly styleChange: EasedMotion;
    readonly peekEntrance: Spring;
    readonly peekDismissal: Spring;
    readonly palette: EasedMotion;
    readonly recovery: EasedMotion;
    readonly contentReveal: EasedMotion;
    readonly addressSwapOut: EasedMotion;
    readonly addressSwapIn: DelayedSpring;
    readonly contentNavigation: Spring;
    readonly utilityFanReveal: Spring;
    readonly onboardingStep: Spring;
    readonly onboardingSheet: Spring;
    readonly onboardingBackdropChange: EasedMotion;
    readonly onboardingHandOver: Spring;
    readonly setupChips: Spring;
    readonly setupChipFeedback: Spring;
    readonly guideChapter: EasedMotion;
    readonly guideStage: Spring;
    readonly loadingProgress: Spring;
    readonly downloadFlightAppearance: EasedMotion;
    readonly downloadFlightTravel: EasedMotion & { readonly delay: number };
    readonly contentState: Spring;
    readonly controlState: EasedMotion;
    readonly reloadTurnOut: EasedMotion;
    readonly reloadTurnIn: EasedMotion;
    readonly paletteOpening: Spring;
    readonly stopSymbolDelay: number;
    readonly completionHold: number;
    readonly completionSweep: number;
}

// #endregion

/**
 * Projects the core's generated design token sets into the frozen objects the
 * desktop interface reads, adding only Windows font stacks.
 */
export class DesignTokens {
    // #region Static Variables

    public static readonly shared = new DesignTokens();

    // #endregion

    // #region Variables

    /** `OhmRadius`: from a compact control to the rounded band of a large brand surface. */
    public readonly radius: RadiusTokens;

    /** `OhmSpacing`. */
    public readonly spacing: SpacingTokens;

    /** `OhmOpacity`. */
    public readonly opacity: OpacityTokens;

    /** `OhmLayout`. */
    public readonly layout: LayoutTokens;

    /** `OhmBrandPalette`, as RGB tuples. */
    public readonly brand: BrandPaletteTokens;

    /** `OhmBrandTheme`: the brand's roles in each scheme, as RGB tuples. */
    public readonly brandTheme: BrandThemeTokens;

    /** `OhmColor`'s status tones, light and dark, each 4.5:1 or more as text on Ohm's surfaces. */
    public readonly status: StatusTokens;

    /** `OhmTypography`: platform text face for body copy and bundled Allo for display roles. */
    public readonly typography: TypographyTokens;

    /** Toolbar, row, menu and badge measures projected to SVG viewbox units. */
    public readonly glyphs = Object.freeze({
        toolbar: DesignTokens.glyph(DesignGlyph.toolbar),
        row: DesignTokens.glyph(DesignGlyph.row),
        menu: DesignTokens.glyph(DesignGlyph.menu),
        menuAccessory: DesignTokens.glyph(DesignGlyph.menuAccessory),
        badge: DesignTokens.glyph(DesignGlyph.badge),
        compactControl: DesignTokens.glyph(DesignGlyph.compactControl),
        rowClose: DesignTokens.glyph(DesignGlyph.rowClose),
        tabStatusMark: DesignTokens.glyph(DesignGlyph.tabStatusMark),
        paletteSearch: DesignTokens.glyph(DesignGlyph.paletteSearch),
        paletteResult: DesignTokens.glyph(DesignGlyph.paletteResult),
        paletteIntent: DesignTokens.glyph(DesignGlyph.paletteIntent),
        paletteFavicon: DesignTokens.glyph(DesignGlyph.paletteFavicon),
        addressSecurity: DesignTokens.glyph(DesignGlyph.addressSecurity),
    });

    /** `OhmMotion`'s starting scale for a surface that grows into view. */
    public readonly entranceScale: number;

    /** `BrowserSidebarSlide` scales every sidebar phase by the chosen reveal length (160 ms by default). */
    public readonly sidebarSlideDefault: number;

    /** `OhmMotion` springs and timing curves shared with the native interface. */
    public readonly motion: MotionTokens;

    private readonly sidebarSpeedRatio: number;

    // #endregion

    // #region Constructors

    /** Builds every frozen design token collection from the core's generated contracts. */
    public constructor() {
        this.entranceScale = DesignMotion.entranceScale;
        this.sidebarSlideDefault = AppearanceNumber.sidebarSlideLength.standard;
        this.sidebarSpeedRatio = this.sidebarSlideDefault / DesignMotion.sidebarSlideStandardMilliseconds;

        this.radius = Object.freeze({
            compact: DesignRadius.compact.points,
            control: DesignRadius.control.points,
            card: DesignRadius.card.points,
            panel: DesignRadius.panel.points,
            band: DesignRadius.band.points,
        });

        this.spacing = Object.freeze({
            extraExtraSmall: DesignSpacing.extraExtraSmall.points,
            extraSmall: DesignSpacing.extraSmall.points,
            small: DesignSpacing.small.points,
            medium: DesignSpacing.medium.points,
            large: DesignSpacing.large.points,
            extraLarge: DesignSpacing.extraLarge.points,
            extraExtraLarge: DesignSpacing.extraExtraLarge.points,
            section: DesignSpacing.section.points,
            screen: DesignSpacing.screen.points,
        });

        this.opacity = Object.freeze({
            brandHairline: DesignOpacity.brandHairline.alpha,
            dropIndicator: DesignOpacity.dropIndicator.alpha,
            hover: DesignOpacity.hover.alpha,
            selection: DesignOpacity.selection.alpha,
            selectionBorder: DesignOpacity.selectionBorder.alpha,
            selectionShadow: DesignOpacity.selectionShadow.alpha,
            chromeSurface: DesignOpacity.chromeSurface.alpha,
            border: DesignOpacity.border.alpha,
            darkSelectionLift: DesignOpacity.darkSelectionLift.alpha,
            darkSelectionBorder: DesignOpacity.darkSelectionBorder.alpha,
            disabled: DesignOpacity.disabled.alpha,
            unfocusedChrome: DesignOpacity.unfocusedChrome.alpha,
            controlShadow: DesignOpacity.controlShadow.alpha,
            statusFill: DesignOpacity.statusFill.alpha,
        });

        this.layout = Object.freeze({
            hairline: DesignLayout.hairline.points,
            focusRing: DesignLayout.focusRing.points,
            pinnedAccentBorderWidth: DesignLayout.pinnedAccentBorderWidth.points,
            sidebarRowHeight: DesignLayout.sidebarRowHeight.points,
        });

        this.brand = Object.freeze({
            ink: DesignTokens.rgb(DesignBrandPalette.ink.color),
            slate: DesignTokens.rgb(DesignBrandPalette.slate.color),
            cinder: DesignTokens.rgb(DesignBrandPalette.cinder.color),
            charcoal: DesignTokens.rgb(DesignBrandPalette.charcoal.color),
            cream: DesignTokens.rgb(DesignBrandPalette.cream.color),
            paper: DesignTokens.rgb(DesignBrandPalette.paper.color),
            parchment: DesignTokens.rgb(DesignBrandPalette.parchment.color),
            hairline: DesignTokens.rgb(DesignBrandPalette.hairline.color),
            ohmBlue: DesignTokens.rgb(DesignBrandPalette.ohmBlue.color),
            butter: DesignTokens.rgb(DesignBrandPalette.butter.color),
            coral: DesignTokens.rgb(DesignBrandPalette.coral.color),
            sky: DesignTokens.rgb(DesignBrandPalette.sky.color),
            sage: DesignTokens.rgb(DesignBrandPalette.sage.color),
            gold: DesignTokens.rgb(DesignBrandPalette.gold.color),
        });

        this.brandTheme = Object.freeze({
            accent: DesignTokens.pair(DesignBrandTheme.accent),
            accentText: DesignTokens.pair(DesignBrandTheme.accentText),
            action: DesignTokens.pair(DesignBrandTheme.action),
            canvas: DesignTokens.pair(DesignBrandTheme.canvas),
            surface: DesignTokens.pair(DesignBrandTheme.surface),
            label: DesignTokens.pair(DesignBrandTheme.label),
            flyout: DesignTokens.pair(DesignBrandTheme.flyout),
            qrSurface: DesignTokens.pair(DesignBrandTheme.qrSurface),
            qrInk: DesignTokens.pair(DesignBrandTheme.qrInk),
            textDisplay: DesignTokens.pair(DesignBrandTheme.textDisplay),
            textSecondary: DesignTokens.pair(DesignBrandTheme.textSecondary),
        });

        this.status = Object.freeze({
            danger: DesignTokens.pair(StatusTone.danger),
            warning: DesignTokens.pair(StatusTone.warning),
            success: DesignTokens.pair(StatusTone.success),
        });

        this.typography = Object.freeze({
            system: DesktopTypography.text,
            display: DesktopTypography.display,
            displayWeight: DesignTypography.displayWeight,
            displayPageSize: DesignTypography.displayPage.size,
            displaySectionSize: DesignTypography.displaySection.size,
            roles: DesktopTypography.all,
        });

        this.motion = Object.freeze({
            press: this.eased(DesignMotion.press),
            surface: this.eased(DesignMotion.surface),
            sidebarScrollBubble: this.eased(DesignMotion.sidebarScrollBubble),
            hover: this.eased(DesignMotion.hover),
            selection: this.eased(DesignMotion.selection),
            colorPop: this.spring(DesignMotion.colorPop),
            step: this.spring(DesignMotion.step),
            collection: this.spring(DesignMotion.collection),
            dragPreview: this.spring(DesignMotion.dragPreview),
            dragSource: this.spring(DesignMotion.dragSource),
            navigation: this.spring(DesignMotion.navigation),
            chrome: this.spring(DesignMotion.chrome),
            sidebarMorph: this.spring(DesignMotion.sidebarMorph),
            floatingPane: this.spring(DesignMotion.floatingPane),
            sidebarDrawer: this.spring(DesignMotion.sidebarDrawer),
            sidebarDockApproach: this.spring(DesignMotion.sidebarDockApproach),
            sidebarDockAttachment: this.spring(DesignMotion.sidebarDockAttachment),
            sidebarReveal: this.spring(DesignMotion.sidebarReveal),
            sidebarRetreat: this.spring(DesignMotion.sidebarRetreat),
            spaceShortcutSidebarHold: DesignMotion.spaceShortcutSidebarHoldMilliseconds / 1000,
            sidebarRevealZonePreview: {
                ...this.eased(DesignMotion.sidebarRevealZonePreview),
                delay: (DesignMotion.sidebarRevealZonePreview.delayMilliseconds ?? 0) / 1000,
            },
            tabPreview: this.spring(DesignMotion.tabPreview),
            toolbar: this.spring(DesignMotion.toolbar),
            feedbackPresentation: this.spring(DesignMotion.feedbackPresentation),
            dismissal: this.eased(DesignMotion.dismissal),
            disclosure: this.spring(DesignMotion.disclosure),
            spaceSwipe: this.spring(DesignMotion.spaceSwipe),
            spacePager: {
                duration: DesignMotion.spaceSwipe.durationMilliseconds / 1000,
                firstControlX: DesignMotion.spacePagerFirstControlX,
                firstControlY: DesignMotion.spacePagerFirstControlY,
                secondControlX: DesignMotion.spacePagerSecondControlX,
                secondControlY: DesignMotion.spacePagerSecondControlY,
            },
            scrollAlignment: this.spring(DesignMotion.scrollAlignment),
            styleChange: this.eased(DesignMotion.styleChange),
            peekEntrance: this.spring(DesignMotion.desktopPeekEntrance),
            peekDismissal: this.spring(DesignMotion.peekDismissal),
            palette: this.eased(DesignMotion.palette),
            recovery: this.eased(DesignMotion.recovery),
            contentReveal: this.eased(DesignMotion.contentReveal),
            addressSwapOut: this.eased(DesignMotion.addressSwapOut),
            addressSwapIn: this.delayedSpring(DesignMotion.addressSwapIn),
            contentNavigation: this.spring(DesignMotion.contentNavigation),
            loadingProgress: this.spring(DesignMotion.loadingProgress),
            downloadFlightAppearance: this.eased(DesignMotion.downloadFlightAppearance),
            downloadFlightTravel: {
                ...this.eased(DesignMotion.downloadFlightTravel),
                delay: (DesignMotion.downloadFlightTravel.delayMilliseconds ?? 0) / 1000,
            },
            contentState: this.spring(DesignMotion.contentState),
            controlState: this.eased(DesignMotion.controlState),
            reloadTurnOut: this.eased(DesignMotion.reloadTurnOut),
            reloadTurnIn: this.eased(DesignMotion.reloadTurnIn),
            paletteOpening: this.spring(DesignMotion.paletteOpening),
            stopSymbolDelay: DesignMotion.stopSymbolDelayMilliseconds,
            completionHold: DesignMotion.completionHoldMilliseconds,
            completionSweep: DesignMotion.completionSweepMilliseconds,
            utilityFanReveal: this.spring(DesignMotion.utilityFanReveal),
            onboardingStep: this.spring(DesignMotion.onboardingStep),
            onboardingSheet: this.spring(DesignMotion.onboardingSheet),
            onboardingBackdropChange: this.eased(DesignMotion.onboardingBackdropChange),
            onboardingHandOver: this.spring(DesignMotion.onboardingHandOver),
            setupChips: this.spring(DesignMotion.setupChips),
            setupChipFeedback: this.spring(DesignMotion.setupChipFeedback),
            guideChapter: this.eased(DesignMotion.guideChapter),
            guideStage: this.spring(DesignMotion.guideStage),
        });
    }

    // #endregion

    // #region Actions - Projection

    private static rgb(color: DesignRgb): RgbChannels {
        return [color.red, color.green, color.blue];
    }

    private static glyph(role: DesignGlyph): { readonly size: number; readonly strokeWidth: number } {
        // Outline vectors have a 24-unit grid. Regular and semibold follow
        // the optical weight of the sidebar labels they sit beside.
        return Object.freeze({ size: role.size, strokeWidth: role.weight / 400 + 0.75 });
    }

    private static pair(role: { readonly light: DesignRgb; readonly dark: DesignRgb }): ColorPair {
        return { light: DesignTokens.rgb(role.light), dark: DesignTokens.rgb(role.dark) };
    }

    private spring(token: DesignMotion): Spring {
        if (token.bounce === null) {
            throw new Error(`DesignMotion.${token.name} has no spring bounce.`);
        }
        const seconds = token.durationMilliseconds / 1000;
        const visualDuration = token.scalesWithSidebarSlide ? seconds * this.sidebarSpeedRatio : seconds;
        return { type: "spring", visualDuration, bounce: token.bounce };
    }

    private delayedSpring(token: DesignMotion): DelayedSpring {
        const base = this.spring(token);
        const delay = (token.delayMilliseconds ?? 0) / 1000;
        return { type: base.type, visualDuration: base.visualDuration, bounce: base.bounce, delay };
    }

    private eased(token: DesignMotion): EasedMotion {
        if (token.ease === null) {
            throw new Error(`DesignMotion.${token.name} has no easing curve.`);
        }
        return { duration: token.durationMilliseconds / 1000, ease: MotionEaseName.of(token.ease) };
    }

    // #endregion
}
