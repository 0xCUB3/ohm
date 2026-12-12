import { tick } from "svelte";

import { EnginePresentationResponder, type PageCaptured } from "@ohm/contracts";
import type { OhmKernel } from "@ohm/core-client";
import { motion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import { type PageStill, PageStills } from "../spaces/PageStills";

/** The Quick Window's last frame while its page moves to a tab or leaves. */
export class QuickWindowStill extends EnginePresentationResponder {
    // #region Variables

    private readonly core: OhmKernel;
    private readonly stills = new PageStills();
    private settled: (() => void) | undefined;
    private capturing = $state<string>();
    public image = $state.raw<PageStill | null>(null);

    // #endregion

    // #region Constructors

    public constructor(core: OhmKernel) {
        super();
        this.core = core;
        $effect(() => {
            void this.stills.version;
            const pageId = this.capturing;
            if (pageId && this.stills.still(pageId)) this.settled?.();
        });
        $effect(() => () => this.stills.clear());
    }

    // #endregion

    // #region Actions - Handoff

    /** Takes a decoded still while the embed is live, with a short bound if it cannot provide one. */
    public async hold(pageId: string | null, host: HTMLElement | undefined): Promise<void> {
        if (!pageId || !host?.querySelector(".page-frame")) return;
        this.capturing = pageId;
        const stopShowing = this.stills.showing(host, pageId);
        try {
            await new Promise<void>((resolve) => {
                const finish = (): void => {
                    clearTimeout(timer);
                    this.settled = undefined;
                    resolve();
                };
                const timer = setTimeout(finish, Timed.of(motion.contentReveal).duration);
                this.settled = finish;
                this.stills.leaving(this.core);
            });
            this.image = this.stills.still(pageId);
            if (this.image) await tick();
        } finally {
            stopShowing();
            this.capturing = undefined;
        }
    }

    /** Reveals the live page when the move is refused. */
    public reset(): void {
        this.image = null;
        this.stills.clear();
        this.settled?.();
    }

    public override pageCaptured(report: PageCaptured): void {
        this.stills.received(report);
    }

    // #endregion
}
