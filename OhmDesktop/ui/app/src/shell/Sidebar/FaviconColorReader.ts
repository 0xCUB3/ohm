import { SvelteMap } from "svelte/reactivity";

import { FaviconColors, type FaviconPalette, type TabIconAccent } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

// #region Types

interface DecodedIcon {
    readonly rgbaPixels: Uint8Array;
    readonly width: number;
    readonly height: number;
}

// #endregion

/**
 * Reads each favicon's colors from the core (`FaviconColors`) and caches them
 * by icon and site theme, matching the Mac's `BrowserFaviconPaletteLoader` and
 * `FaviconPaletteExtractor+ImageIO`. Decodes an icon into at most 64x64
 * straight-alpha RGBA pixels, asks the core once per distinct pixel artwork and
 * theme, and never computes a color itself.
 */
export class FaviconColorReader {
    // #region Static Variables

    /** The most cached palettes kept before the oldest leaves, matching `BrowserFaviconPaletteLoader.cacheLimit`. */
    private static readonly cacheLimit = 128;

    /** The fallback side when an image has no intrinsic dimensions, such as a viewBox-only SVG. */
    private static readonly defaultDimension = 32;

    /** The longest side an icon is sampled at, matching `FaviconPaletteExtractor+ImageIO`'s `maximumSampleDimension`. */
    private static readonly maximumDimension = 64;

    private static readonly empty: FaviconPalette = { ring: null, prominent: [] };
    private static readonly emptyPixels = new Uint8Array(0);
    private static readonly keyChunkSize = 4096;

    // #endregion

    // #region Variables

    private readonly core: OhmKernel;
    private readonly bySource = new SvelteMap<string, FaviconPalette>();
    private readonly byPixels = new Map<string, FaviconPalette>();
    private readonly inFlightBySource = new Map<string, Promise<FaviconPalette | null>>();
    private readonly inFlightByPixels = new Map<string, Promise<FaviconPalette | null>>();
    private readonly rememberedRings = new Map<string, string | null>();

    // #endregion

    // #region Constructors

    public constructor(core: OhmKernel) {
        this.core = core;
    }

    // #endregion

    // #region Actions - Reading

    /**
     * The CSS ring color for a pinned tile (`tabId`) wearing `source` and
     * `siteTheme`, or null when neither yields a ring color. Returns a cached
     * answer synchronously so a known icon rings at once; while an uncached
     * icon or theme is in flight, keeps the tile's last settled ring so the
     * tile does not flash.
     */
    public ringFor(tabId: string, source: string | null, siteTheme: TabIconAccent | null): string | null {
        const palette = this.paletteFor(source, siteTheme);
        if (palette !== undefined) {
            const ring = palette.ring ? FaviconColorReader.cssColor(palette.ring) : null;
            this.rememberRing(tabId, ring);
            return ring;
        }
        return this.rememberedRings.get(tabId) ?? null;
    }

    /**
     * The CSS color a page's declared `siteTheme` gives the bars that show a
     * tab's sound, or null while it gives none or is being answered.
     */
    public themeColorOf(siteTheme: TabIconAccent | null): string | null {
        const ring = this.paletteFor(null, siteTheme)?.ring;
        return ring ? FaviconColorReader.cssColor(ring) : null;
    }

    /**
     * The core's `FaviconPalette` for `source` and `siteTheme` if already
     * cached, or `undefined` while it is being decoded and answered.
     */
    public paletteFor(source: string | null, siteTheme: TabIconAccent | null): FaviconPalette | undefined {
        if (!source && !siteTheme) return FaviconColorReader.empty;
        const key = FaviconColorReader.sourceKey(source, siteTheme);
        const cached = this.bySource.get(key);
        if (cached !== undefined) return cached;
        void this.resolve(key, source, siteTheme);
        return undefined;
    }

    private resolve(
        key: string,
        source: string | null,
        siteTheme: TabIconAccent | null,
    ): Promise<FaviconPalette | null> {
        const active = this.inFlightBySource.get(key);
        if (active) return active;
        const task = this.load(source, siteTheme)
            .then((palette) => {
                if (palette !== null) this.rememberSource(key, palette);
                return palette;
            })
            .finally(() => {
                this.inFlightBySource.delete(key);
            });
        this.inFlightBySource.set(key, task);
        return task;
    }

    private async load(source: string | null, siteTheme: TabIconAccent | null): Promise<FaviconPalette | null> {
        const decoded = source ? await this.decode(source) : null;
        if (!decoded && !siteTheme) return FaviconColorReader.empty;
        const rgbaPixels = decoded ? decoded.rgbaPixels : FaviconColorReader.emptyPixels;
        const width = decoded ? decoded.width : 0;
        const height = decoded ? decoded.height : 0;
        return this.queryCore(rgbaPixels, width, height, siteTheme);
    }

    private queryCore(
        rgbaPixels: Uint8Array,
        width: number,
        height: number,
        siteTheme: TabIconAccent | null,
    ): Promise<FaviconPalette | null> {
        const key = FaviconColorReader.pixelKey(rgbaPixels, width, height, siteTheme);
        const cached = this.byPixels.get(key);
        if (cached !== undefined) return Promise.resolve(cached);
        const active = this.inFlightByPixels.get(key);
        if (active) return active;
        const task = this.core
            .query(FaviconColors({ rgbaPixels, width, height, siteTheme }))
            .then(
                (palette) => {
                    this.rememberPixels(key, palette);
                    return palette;
                },
                () => null,
            )
            .finally(() => {
                this.inFlightByPixels.delete(key);
            });
        this.inFlightByPixels.set(key, task);
        return task;
    }

    private decode(source: string): Promise<DecodedIcon | null> {
        return new Promise((resolve) => {
            const image = new Image();
            image.onload = (): void => resolve(this.sample(image));
            image.onerror = (): void => resolve(null);
            image.src = source;
        });
    }

    private sample(image: HTMLImageElement): DecodedIcon | null {
        const rawWidth = image.naturalWidth || FaviconColorReader.defaultDimension;
        const rawHeight = image.naturalHeight || FaviconColorReader.defaultDimension;
        const largest = Math.max(rawWidth, rawHeight);
        const scale = largest > FaviconColorReader.maximumDimension ? FaviconColorReader.maximumDimension / largest : 1;
        const width = Math.max(1, Math.round(rawWidth * scale));
        const height = Math.max(1, Math.round(rawHeight * scale));
        const canvas = document.createElement("canvas");
        canvas.width = width;
        canvas.height = height;
        const context = canvas.getContext("2d", { willReadFrequently: true });
        if (!context) return null;
        try {
            context.imageSmoothingQuality = "low";
            context.drawImage(image, 0, 0, width, height);
            const { data } = context.getImageData(0, 0, width, height);
            return {
                rgbaPixels: new Uint8Array(data.buffer, data.byteOffset, data.byteLength),
                width,
                height,
            };
        } catch {
            // An icon whose origin forbids pixel reads keeps the tile's fallback ring.
            return null;
        }
    }

    // #endregion

    // #region Actions - Caching

    private rememberSource(key: string, palette: FaviconPalette): void {
        this.bySource.set(key, palette);
        FaviconColorReader.evictOldest(this.bySource);
    }

    private rememberPixels(key: string, palette: FaviconPalette): void {
        this.byPixels.set(key, palette);
        FaviconColorReader.evictOldest(this.byPixels);
    }

    private rememberRing(tabId: string, ring: string | null): void {
        this.rememberedRings.set(tabId, ring);
        FaviconColorReader.evictOldest(this.rememberedRings);
    }

    private static evictOldest<V>(entries: Map<string, V>): void {
        while (entries.size > FaviconColorReader.cacheLimit) {
            const oldest = entries.keys().next().value;
            if (oldest === undefined) return;
            entries.delete(oldest);
        }
    }

    // #endregion

    // #region Actions - Formatting

    private static sourceKey(source: string | null, siteTheme: TabIconAccent | null): string {
        return `${source ?? ""}|${FaviconColorReader.themeKey(siteTheme)}`;
    }

    private static themeKey(siteTheme: TabIconAccent | null): string {
        return siteTheme ? `${siteTheme.red},${siteTheme.green},${siteTheme.blue}` : "";
    }

    private static pixelKey(
        pixels: Uint8Array,
        width: number,
        height: number,
        siteTheme: TabIconAccent | null,
    ): string {
        const chunks: string[] = [`${width}x${height}|${FaviconColorReader.themeKey(siteTheme)}|`];
        for (let offset = 0; offset < pixels.byteLength; offset += FaviconColorReader.keyChunkSize) {
            chunks.push(String.fromCharCode(...pixels.subarray(offset, offset + FaviconColorReader.keyChunkSize)));
        }
        return chunks.join("");
    }

    private static cssColor(color: TabIconAccent): string {
        const channel = (value: number): number => Math.round(Math.min(1, Math.max(0, value)) * 255);
        return `rgb(${channel(color.red)} ${channel(color.green)} ${channel(color.blue)})`;
    }

    // #endregion
}
