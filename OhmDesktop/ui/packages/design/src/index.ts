/**
 * Ohm's design tokens for the desktop interface, read from the core's
 * generated contracts (`@ohm/contracts`) so every value lives once in
 * `OhmKernel`.
 */

import { DesignTokens } from "./DesignTokens";

const tokens = DesignTokens.shared;

/** `OhmRadius`: from a compact control to the rounded band of a large brand surface. */
export const radius = tokens.radius;

/** `OhmSpacing`. */
export const spacing = tokens.spacing;

/** `OhmOpacity`. */
export const opacity = tokens.opacity;

/** `OhmLayout`. */
export const layout = tokens.layout;

/**
 * `OhmBrandPalette`, as RGB: cream, paper and ink for grounds and text,
 * Ohm blue for anything a person can press or select, and butter, coral
 * and sky, the three paper banners of the mark, kept for the mark, ohms,
 * gradients and marketing, never for actions.
 */
export const brand = tokens.brand;

/**
 * `OhmBrandTheme`: the brand's roles in each scheme, as RGB. Cream and paper
 * become cinder and charcoal in dark mode, and Ohm blue is lifted so it stays
 * readable without reading as another color.
 */
export const brandTheme = tokens.brandTheme;

/** `OhmColor`'s status tones, light and dark, each 4.5:1 or more as text on Ohm's surfaces. */
export const status = tokens.status;

/** `OhmTypography` uses the platform text face for body copy and bundled Allo for display roles. */
export const typography = tokens.typography;

/** Baseline optical size and weight for desktop symbols. */
export const glyphs = tokens.glyphs;

/** `OhmMotion`'s starting scale for a surface that grows into view. */
export const entranceScale = tokens.entranceScale;

/** `BrowserSidebarSlide` scales every sidebar phase by the chosen reveal length (160 ms by default). */
export const sidebarSlideDefault = tokens.sidebarSlideDefault;

/** `OhmMotion` springs and timing curves shared with the native interface. */
export const motion = tokens.motion;

export { DesignStylesheet } from "./DesignStylesheet";
export { type Spring, type SpringCurve, SpringMotion } from "./SpringMotion";
