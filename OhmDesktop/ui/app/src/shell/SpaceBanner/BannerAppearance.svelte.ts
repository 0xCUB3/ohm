import { MediaQuery } from "svelte/reactivity";

import { SpaceBannerPattern, type SpaceBranding, type SpacePaint } from "@ohm/contracts";

import { BannerField } from "./BannerField";

/**
 * Accessibility-aware opacity, readability fade, grain strength and SVG field
 * for `BannerLayers`, matching the Mac's `BrowserSpaceBannerBackground`
 * readability and strength rules from `SpaceBannerPattern`.
 */
export class BannerAppearance {
    // #region Static Variables

    /** Reduced-transparency grain opacity on Windows (where grain stays one canvas layer). */
    private static readonly reducedTransparencyGrainOpacity = 0.24;

    // #endregion

    // #region Variables

    private readonly reducedTransparency: MediaQuery;
    private readonly moreContrast: MediaQuery;
    private readonly gradientId: string;

    // #endregion

    // #region Constructors

    public constructor(uid: string) {
        this.reducedTransparency = new MediaQuery("(prefers-reduced-transparency: reduce)");
        this.moreContrast = new MediaQuery("(prefers-contrast: more)");
        this.gradientId = `space-banner-${uid.replace(/:/g, "")}`;
    }

    // #endregion

    // #region Actions - Layers

    /** The SVG field opacity for `branding`. */
    public fieldOpacity(branding: SpaceBranding): number {
        return this.reducedTransparency.current
            ? Math.max(branding.bannerStrength, SpaceBannerPattern.reducedTransparencyMinimumStrength)
            : branding.bannerStrength;
    }

    /** The readability veil opacity for `branding`, using `shownFade` when dimmed. */
    public fade(branding: SpaceBranding, shownFade: number | undefined): number {
        const base = shownFade ?? branding.readabilityFade;
        const configured = this.reducedTransparency.current
            ? Math.max(base, SpaceBannerPattern.reducedTransparencyMinimumFade)
            : base;
        const bonus = this.moreContrast.current ? SpaceBannerPattern.increasedContrastFadeBonus : 0;
        return Math.min(
            configured * SpaceBannerPattern.readabilityFadeFactor + bonus,
            SpaceBannerPattern.maximumReadabilityFade,
        );
    }

    /** The grain overlay opacity for `branding`. */
    public grainOpacity(branding: SpaceBranding): number {
        const factor = this.reducedTransparency.current
            ? BannerAppearance.reducedTransparencyGrainOpacity
            : SpaceBannerPattern.fullGrainOpacity;
        return branding.textureStrength * factor;
    }

    /** The SVG field shapes and gradient definitions for `branding` and `paint` at `width` by `height`. */
    public field(branding: SpaceBranding, paint: SpacePaint, width: number, height: number): BannerField {
        return new BannerField(branding, paint, this.gradientId, width, height);
    }

    // #endregion
}
