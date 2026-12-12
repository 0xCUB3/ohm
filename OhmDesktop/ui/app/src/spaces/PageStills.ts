import { createSubscriber } from "svelte/reactivity";

import { CapturePage, type PageCaptured } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

import type { PageCapture } from "./PageCapture";
import { PageDrawRequest } from "./PageDrawRequest";
import { PageStillRequest } from "./PageStillRequest";

// #region Types

/** A page as its card last showed it, at the card's size in CSS pixels, drawn at the screen's own pixels. */
export interface PageStill {
    readonly url: string;
    readonly width: number;
    readonly height: number;
}

// #endregion

/**
 * Still pictures of the pages the window's cards show, for the Space pager.
 * Chromium lets go of what a hidden page has drawn, so a page coming back on
 * screen draws itself again, which an integrated GPU can't fit between the
 * frames of a slide. So the pages the window shows are pictured whole as it
 * is about to leave their Space, and the card that brings one back slides in
 * as that picture with the page left asleep; the page wakes once the strip
 * has landed, and the picture goes once the page has drawn. The window keeps the
 * latest few, in memory only.
 */
export class PageStills {
    // #region Static Variables

    /** The latest stills to keep in the window. */
    private static readonly kept = 6;

    /** The longest a woken page can hold its still while it draws. */
    private static readonly drawnTimeout = 1000;

    /** Page stills shared by the window's surfaces. */
    public static readonly shared = new PageStills();

    // #endregion

    // #region Variables

    /** Each still with its picture and when it was asked for, so an older capture never replaces a newer one. */
    private readonly stills = new Map<
        string,
        PageStill & { readonly image: HTMLImageElement; readonly askedAt: number }
    >();
    private readonly asked = new Map<string, PageCapture>();
    private readonly shown = new Map<HTMLElement, string>();
    private readonly listeners = new Set<() => void>();
    private generation = 0;
    private cleared = 0;

    /** Counts the stills kept, so a card waiting beside the shown Space draws one that comes after it did. */
    public get version(): number {
        this.trackVersion();
        return this.generation;
    }

    private readonly trackVersion: () => void;

    // #endregion

    // #region Constructors

    /** Starts the document's stills and their reactive version. */
    public constructor() {
        this.trackVersion = createSubscriber((update) => this.subscribe(update));
    }

    // #endregion

    // #region Actions - Capture

    private subscribe(listener: () => void): () => void {
        this.listeners.add(listener);
        return () => void this.listeners.delete(listener);
    }

    /** Follows a card the window shows its page in, at rest, until it goes. */
    public showing(card: HTMLElement, pageId: string): () => void {
        this.shown.set(card, pageId);
        return () => {
            if (this.shown.get(card) === pageId) this.shown.delete(card);
        };
    }

    /**
     * Pictures every page the window shows, as it is about to ask the core for
     * another Space. Asked first, the pictures are taken while the pages still
     * show: the core hides a page the window leaves, and a slide's first frame
     * moves its card, after which a hidden page draws no frame to take one from.
     */
    public leaving(core: OhmKernel): void {
        for (const [card, pageId] of this.shown) {
            const box = card.getBoundingClientRect();
            if (box.width > 0 && box.height > 0) this.capture(core, pageId, box.width, box.height);
        }
    }

    /** Asks the page's engine for a picture of all of it, at the card's size in CSS pixels. */
    private capture(core: OhmKernel, pageId: string, width: number, height: number): void {
        const now = performance.now();
        for (const [captureId, asked] of this.asked) {
            // A picture still on its way stands; one whose answer never came gives way.
            if (asked.expiredAt(now)) {
                this.asked.delete(captureId);
                continue;
            }
            if (asked.captures(pageId)) return;
        }
        const captureId = crypto.randomUUID();
        this.asked.set(captureId, new PageStillRequest(pageId, width, height, now));
        const forget = (): boolean => this.asked.delete(captureId);
        // A width of nothing takes the picture at the page's own pixels.
        void core
            .request(CapturePage({ pageId, captureId, area: null, width: 0 }))
            .then((accepted) => accepted || forget(), forget);
    }

    /**
     * Waits until the page has drawn a frame since it woke: the engine takes a
     * picture of a page from its next frame, so a picture of one pixel comes
     * once there is one, or after a second if none comes.
     */
    public drawn(core: OhmKernel, pageId: string): Promise<void> {
        return new Promise((resolve) => {
            const captureId = crypto.randomUUID();
            const done = (): void => {
                clearTimeout(timer);
                this.asked.delete(captureId);
                resolve();
            };
            const timer = setTimeout(done, PageStills.drawnTimeout);
            this.asked.set(captureId, new PageDrawRequest(done));
            void core
                .request(CapturePage({ pageId, captureId, area: { x: 0, y: 0, width: 1, height: 1 }, width: 1 }))
                .then((accepted) => accepted || done(), done);
        });
    }

    /** Takes a capture this window asked for: keeps a still once it's decoded, or lets a wait for a frame end. */
    public received(captured: PageCaptured): void {
        const asked = this.asked.get(captured.captureId);
        if (!asked) return;
        this.asked.delete(captured.captureId);
        asked.receive(this, captured);
    }

    /** Decodes the pixels from a still capture before exposing them to a card. */
    public decode(asked: PageStillRequest, captured: PageCaptured): void {
        if (!captured.png) return;
        const url = URL.createObjectURL(new Blob([captured.png as Uint8Array<ArrayBuffer>], { type: "image/png" }));
        const image = new Image();
        image.src = url;
        // Decoded before it's offered, so a card that shows it draws it on its first frame.
        const cleared = this.cleared;
        image.decode().then(
            () => {
                const previous = this.stills.get(asked.pageId);
                if (cleared !== this.cleared || (previous && previous.askedAt > asked.at)) {
                    URL.revokeObjectURL(url);
                    return;
                }
                if (previous) URL.revokeObjectURL(previous.url);
                this.stills.delete(asked.pageId);
                this.stills.set(asked.pageId, {
                    url,
                    width: asked.width,
                    height: asked.height,
                    image,
                    askedAt: asked.at,
                });
                for (const [pageId, still] of this.stills) {
                    if (this.stills.size <= PageStills.kept) break;
                    URL.revokeObjectURL(still.url);
                    this.stills.delete(pageId);
                }
                this.generation++;
                for (const listener of this.listeners) listener();
            },
            () => URL.revokeObjectURL(url),
        );
    }

    /** The page's latest still, or null while there is none. */
    public still(pageId: string): PageStill | null {
        return this.stills.get(pageId) ?? null;
    }

    /** Lets every still go, as the window closes. */
    public clear(): void {
        this.cleared++;
        for (const still of this.stills.values()) URL.revokeObjectURL(still.url);
        this.stills.clear();
        for (const asked of this.asked.values()) asked.cancel();
        this.asked.clear();
    }

    // #endregion
}
