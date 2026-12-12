import { prefersReducedMotion } from "svelte/motion";

import { DesignMotion } from "@ohm/contracts";

import type { TabStatusPresentation } from "./TabStatusPresentation.svelte";

// #region Types

/** The tab whose sound the bars follow, read as it stands now. */
export interface TabEqualizerSource {
    readonly status: TabStatusPresentation;
}

// #endregion

/**
 * Bars along the bottom of a tab while its page plays sound, as the Mac's
 * `BrowserTabEqualizerLayer`: one bar per band the engine measures, lowest on
 * the leading edge, side by side with no gap, easing to each new measure.
 * Without a measure the bars step through heights of their own. Reduce Motion
 * holds them at rest.
 */
export class TabEqualizerModel {
    // #region Static Variables

    /** The bars across the tab, one per band the engine measures. */
    public static readonly barCount = 24;

    /** The share of the tab's height a bar always keeps, and how much more it reaches at its peak. */
    private static readonly restingHeight = 0.12;
    private static readonly peakHeight = 0.6;

    public static readonly bars = Array.from({ length: TabEqualizerModel.barCount }, (_, index) => index);

    // #endregion

    // #region Variables

    private readonly source: TabEqualizerSource;

    /** The last measure, one level from 0 to 1 per bar, or null before the engine has measured. */
    private levels = $state.raw<readonly number[] | null>(null);

    public get color(): string {
        return this.source.status.barColor;
    }

    // #endregion

    // #region Constructors

    /** Follows the page's sound while the bars show and motion is allowed, during the component's initialization. */
    public constructor(source: TabEqualizerSource) {
        this.source = source;
        $effect(() => {
            if (prefersReducedMotion.current) return;
            const stop = this.source.status.listen((bands) => this.measured(bands));
            return () => {
                stop();
                this.levels = null;
            };
        });
    }

    // #endregion

    // #region Actions - Measuring

    /** Takes a new measure, sampling the engine's bands across the bars. */
    private measured(bands: Uint8Array): void {
        if (bands.length === 0) return;
        this.levels = TabEqualizerModel.bars.map((index) => {
            const place = (index / (TabEqualizerModel.barCount - 1)) * (bands.length - 1);
            const lower = Math.floor(place);
            const upper = Math.min(lower + 1, bands.length - 1);
            return (bands[lower] + (bands[upper] - bands[lower]) * (place - lower)) / 255;
        });
    }

    /** Publishes one compositor track per bar following BrowserTabEqualizerLayer. */
    public attach(element: HTMLElement, index: number): void {
        let animation: Animation | undefined;
        const transform = (level: number): string =>
            `scaleY(${TabEqualizerModel.restingHeight + TabEqualizerModel.peakHeight * level})`;
        $effect(() => {
            const levels = this.levels;
            const reduces = prefersReducedMotion.current;
            const from = animation ? getComputedStyle(element).transform : transform(0);
            animation?.cancel();
            const to = transform(reduces ? 0 : (levels?.[index] ?? 0));
            element.style.transform = to;
            if (reduces) return;
            if (levels) {
                animation = element.animate([{ transform: from }, { transform: to }], {
                    duration: DesignMotion.equalizerMeasureSeconds * 1000,
                });
                return;
            }
            const poses = DesignMotion.equalizerCyclePoses;
            const frames = Array.from({ length: poses + 1 }, (_, step) => ({
                transform: transform(TabEqualizerModel.idleLevel(index, step % poses)),
            }));
            animation = element.animate(frames, {
                duration: DesignMotion.equalizerCycleSeconds * 1000,
                iterations: Infinity,
            });
        });
        $effect(() => () => animation?.cancel());
    }

    private static idleLevel(index: number, step: number): number {
        let state = (BigInt(index) * 2_654_435_761n) ^ (BigInt(step) * 40_503n + 97n);
        state = state * 6_364_136_223_846_793_005n + 1_442_695_040_888_963_407n;
        state = BigInt.asUintN(64, state * 6_364_136_223_846_793_005n + 1_442_695_040_888_963_407n);
        return Number(state >> 40n) / 2 ** 24;
    }

    // #endregion
}
