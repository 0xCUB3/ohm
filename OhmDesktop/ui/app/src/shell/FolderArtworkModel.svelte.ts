import { untrack } from "svelte";

import type { BrandColor, SpaceTextTone } from "@ohm/contracts";
import { motion as tokens } from "@ohm/design";

import { SpringAnimation } from "../animation/SpringAnimation";
import { Timed } from "../animation/Timed";
import { BrandColorStyle } from "../appearance/BrandColorStyle";
import { EmojiIcon } from "../appearance/EmojiIcon";

/** Reactive inputs driving a folder's two-face artwork. */
export interface FolderArtworkSource {
    readonly symbol: string;
    readonly color: BrandColor;
    readonly tone: SpaceTextTone;
    readonly expanded: boolean;
}

/**
 * Geometry, ink tone, glyph resolution, and opening animation for the Mac's
 * `BrowserFolderFaces` / `BrowserFolderGeometry` folder icon.
 */
export class FolderArtworkModel {
    // #region Static Variables

    /** The folder's footprint, a folder symbol's at the sidebar's row size. */
    public static readonly width = 18;
    public static readonly height = 14;
    public static readonly inset = 0.5;

    /** `BrowserFolderGeometry` constants. */
    public static readonly geometry = {
        translation: 3,
        yAngle: 32,
        frontAngle: -30,
        backAngle: 28,
        perspective: 350,
        tabHeight: 0.25,
        tabStart: 0.42,
        tabEnd: 0.58,
        cornerDivisor: 7,
    } as const;

    private static readonly innerWidth = FolderArtworkModel.width - FolderArtworkModel.inset * 2;
    private static readonly innerHeight = FolderArtworkModel.height - FolderArtworkModel.inset * 2;
    private static readonly tabTop = FolderArtworkModel.height * FolderArtworkModel.geometry.tabHeight;
    private static readonly shoulder = FolderArtworkModel.tabTop / 1.5;
    private static readonly cornerRadius = FolderArtworkModel.width / FolderArtworkModel.geometry.cornerDivisor;

    /** The SVG path for the folder's tabbed back face. */
    public static readonly backPath = [
        `M ${FolderArtworkModel.cornerRadius} 0`,
        `L ${FolderArtworkModel.innerWidth * FolderArtworkModel.geometry.tabStart} 0`,
        `L ${FolderArtworkModel.innerWidth * FolderArtworkModel.geometry.tabEnd} ${FolderArtworkModel.shoulder}`,
        `L ${FolderArtworkModel.innerWidth - FolderArtworkModel.cornerRadius} ${FolderArtworkModel.shoulder}`,
        `A ${FolderArtworkModel.cornerRadius} ${FolderArtworkModel.cornerRadius} 0 0 1 ${FolderArtworkModel.innerWidth} ${FolderArtworkModel.shoulder + FolderArtworkModel.cornerRadius}`,
        `L ${FolderArtworkModel.innerWidth} ${FolderArtworkModel.innerHeight - FolderArtworkModel.cornerRadius}`,
        `A ${FolderArtworkModel.cornerRadius} ${FolderArtworkModel.cornerRadius} 0 0 1 ${FolderArtworkModel.innerWidth - FolderArtworkModel.cornerRadius} ${FolderArtworkModel.innerHeight}`,
        `L ${FolderArtworkModel.cornerRadius} ${FolderArtworkModel.innerHeight}`,
        `A ${FolderArtworkModel.cornerRadius} ${FolderArtworkModel.cornerRadius} 0 0 1 0 ${FolderArtworkModel.innerHeight - FolderArtworkModel.cornerRadius}`,
        `L 0 ${FolderArtworkModel.cornerRadius}`,
        `A ${FolderArtworkModel.cornerRadius} ${FolderArtworkModel.cornerRadius} 0 0 1 ${FolderArtworkModel.cornerRadius} 0`,
        "Z",
    ].join(" ");

    /** The height of the folder's front face in CSS pixels. */
    public static readonly frontHeight = Math.max(1, FolderArtworkModel.height - FolderArtworkModel.tabTop);

    /** The inner width of the folder's front face rectangle. */
    public static readonly frontInnerWidth = FolderArtworkModel.width - FolderArtworkModel.inset * 2;

    /** The inner height of the folder's front face rectangle. */
    public static readonly frontInnerHeight = FolderArtworkModel.frontHeight - FolderArtworkModel.inset * 2;

    /** The corner radius of the folder's front face rectangle. */
    public static readonly frontRadius = Math.max(0, FolderArtworkModel.cornerRadius - FolderArtworkModel.inset);

    /** The back face SVG viewBox. */
    public static readonly backViewBox = `${-FolderArtworkModel.inset} ${-FolderArtworkModel.inset} ${FolderArtworkModel.width} ${FolderArtworkModel.height}`;

    /** The front face SVG viewBox. */
    public static readonly frontViewBox = `0 0 ${FolderArtworkModel.width} ${FolderArtworkModel.frontHeight}`;

    /** The default folder symbol names that leave the front face blank. */
    private static readonly defaultSymbols = new Set(["folder", "folder.fill"]);

    // #endregion

    // #region Variables

    private readonly source: FolderArtworkSource;

    /** The CSS fill color for both faces. */
    public get fill(): string {
        return BrandColorStyle.css(this.source.color);
    }

    /** The contrasting ink color for a glyph drawn on the front face. */
    public get ink(): string {
        return this.source.tone.readsLight ? "white" : "black";
    }

    /** The emoji extracted from the folder's symbol, if the person chose one. */
    public get emoji(): string | null {
        return EmojiIcon.emojiOf(this.source.symbol);
    }

    /** The symbol or emoji drawn on the front face, or null for the default folder look. */
    public get glyph(): string | null {
        if (this.emoji) return this.emoji;
        return FolderArtworkModel.isDefaultSymbol(this.source.symbol) ? null : this.source.symbol;
    }

    // #endregion

    // #region Constructors

    public constructor(source: FolderArtworkSource) {
        this.source = source;
    }

    // #endregion

    // #region Actions - Geometry

    /** Opens the folder face about its foot as BrowserFolderFaceProjection does. */
    public attach(element: SVGElement | HTMLElement, front: boolean): void {
        const spring = new SpringAnimation(element);
        const tilt = front ? FolderArtworkModel.geometry.frontAngle : FolderArtworkModel.geometry.backAngle;
        let last = untrack(() => Number(this.source.expanded));
        $effect(() => {
            const to = Number(this.source.expanded);
            void Timed.reducesMotion();
            const from = spring.sample();
            element.style.transform = FolderArtworkModel.faceTransform(to, tilt);
            spring.play(
                tokens.collection,
                from?.pose ?? [last],
                [to],
                ([value]) => ({
                    transform: FolderArtworkModel.faceTransform(value, tilt),
                }),
                from?.velocity,
            );
            last = to;
        });
        $effect(() => () => spring.cancel());
    }

    /** Whether `symbol` is one of the default uncustomized folder symbols. */
    public static isDefaultSymbol(symbol: string): boolean {
        return FolderArtworkModel.defaultSymbols.has(symbol);
    }

    /** `BrowserFolderFaceProjection` at `openness`: tilted about the foot, turned, nudged along, in perspective. */
    private static faceTransform(openness: number, tilt: number): string {
        const geometry = FolderArtworkModel.geometry;
        return `perspective(${geometry.perspective}px) translateX(${geometry.translation * openness}px) rotateY(${geometry.yAngle * openness}deg) rotateX(${tilt * openness}deg)`;
    }

    // #endregion
}
