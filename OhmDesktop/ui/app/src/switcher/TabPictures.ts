import { createSubscriber } from "svelte/reactivity";

import { CapturePage, type PageCaptured } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";

// #region Types

/** A page the window shows that a picture may be taken of. */
export interface PicturedPage {
    readonly pageId: string;
    readonly tabId: string;
    readonly address: string;
}

interface Picture {
    readonly url: string;
    readonly address: string;
    readonly at: number;
}

// #endregion

/**
 * The Mac's BrowserTabPictures: pictures of the pages a window has shown,
 * for the recent-tab switcher, kept in memory for the window only. A page is
 * pictured by its engine at most every 10 seconds, at the same address at
 * most every 30 unless the switcher asks for it fresh, and the window keeps
 * the latest hundred.
 */
export class TabPictures {
    // #region Variables

    private readonly pictures: Map<string, Picture>;
    private readonly asked: Map<string, { readonly tabId: string; readonly address: string }>;
    private readonly listeners: Set<() => void>;
    private readonly follow: () => void;

    // #endregion

    // #region Constructors

    /** Keeps a private collection of pictures for one window. */
    public constructor() {
        this.pictures = new Map();
        this.asked = new Map();
        this.listeners = new Set();
        this.follow = createSubscriber((update) => {
            this.listeners.add(update);
            return () => this.listeners.delete(update);
        });
    }

    // #endregion

    // #region Actions - Pictures

    /** Asks the page's engine for a picture of it, unless one was taken lately. */
    public capture(core: OhmKernel, page: PicturedPage, fresh = false): void {
        const last = this.pictures.get(page.tabId);
        const age = last ? performance.now() - last.at : Infinity;
        if (!fresh && (age < 10_000 || (last?.address === page.address && age < 30_000))) return;
        if ([...this.asked.values()].some((asked) => asked.tabId === page.tabId)) return;
        const captureId = crypto.randomUUID();
        this.asked.set(captureId, { tabId: page.tabId, address: page.address });
        // An engine that won't take the picture sends none, so the tab may be asked again.
        const forget = (): boolean => this.asked.delete(captureId);
        void core
            .request(CapturePage({ pageId: page.pageId, captureId, area: null, width: 320 }))
            .then((started) => started || forget(), forget);
    }

    /** Keeps the picture an engine took for a capture this window asked for. */
    public received(captured: PageCaptured): void {
        const asked = this.asked.get(captured.captureId);
        if (!asked) return;
        this.asked.delete(captured.captureId);
        if (!captured.png) return;
        const previous = this.pictures.get(asked.tabId);
        if (previous) URL.revokeObjectURL(previous.url);
        this.pictures.delete(asked.tabId);
        const url = URL.createObjectURL(new Blob([captured.png as Uint8Array<ArrayBuffer>], { type: "image/png" }));
        this.pictures.set(asked.tabId, { url, address: asked.address, at: performance.now() });
        for (const [tabId, picture] of this.pictures) {
            if (this.pictures.size <= 100) break;
            URL.revokeObjectURL(picture.url);
            this.pictures.delete(tabId);
        }
        for (const listener of this.listeners) listener();
    }

    /** The latest picture of the tab's page, or null while there is none. */
    public picture(tabId: string): string | null {
        this.follow();
        return this.pictures.get(tabId)?.url ?? null;
    }

    /** Lets every picture go, as the window closes. */
    public clear(): void {
        for (const picture of this.pictures.values()) URL.revokeObjectURL(picture.url);
        this.pictures.clear();
        this.asked.clear();
    }

    // #endregion
}
