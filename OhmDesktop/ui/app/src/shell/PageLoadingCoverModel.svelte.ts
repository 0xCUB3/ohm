import { untrack } from "svelte";
import { MediaQuery } from "svelte/reactivity";

import {
    DesignLayout,
    DesignMotion,
    DesignOpacity,
    type PageLoadingPresented,
    PeekLabel,
    PresentPageLoading,
    TextFormat,
} from "@ohm/contracts";
import { motion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import { BrandColorStyle } from "../appearance/BrandColorStyle";
import type { Session } from "../Session";
import { PageAddressLoads } from "./Sidebar/PageAddressLoads.svelte";

// #region Types

interface PageLoadingSource {
    readonly pageId: string | null;
    readonly hidden: boolean;
}

// #endregion

/** The first-paint backdrop and one shimmer pass, as in BrowserPageLoadingCoverView. */
export class PageLoadingCoverModel {
    // #region Variables

    private readonly loads = PageAddressLoads.withinWindow();
    private readonly steady = new MediaQuery(
        "(prefers-reduced-motion: reduce), (prefers-reduced-transparency: reduce), (forced-colors: active)",
    );
    private readonly page = $derived.by(() =>
        this.source.pageId ? this.session.state.pages.get(this.source.pageId) : undefined,
    );
    private readonly hasFailure = $derived(!!this.page?.live.failure || !this.page?.phase.holdsEnginePage);
    private readonly committed = $derived.by(() => {
        const page = this.page;
        if (!page) return false;
        // A page moved from another surface can report an already painted document.
        return this.loads?.hasCommitted(page.id) === true || (this.painted && !this.pending && !!page.live.url);
    });
    private readonly pending = $derived(!!this.page?.live.pendingUrl);
    private readonly loading = $derived(
        this.page ? (this.loads?.isLoading(this.page) ?? this.page.live.isLoading) : false,
    );
    private readonly painted = $derived.by(() =>
        this.source.pageId ? (this.loads?.hasPainted(this.source.pageId) ?? false) : false,
    );
    private answer = $state.raw<{ readonly pageId: string; readonly presentation: PageLoadingPresented }>();
    private cue: ReturnType<typeof setTimeout> | undefined;
    private reveal: Animation | undefined;
    private currentPage: string | null = null;

    public element = $state<HTMLElement>();
    public visible = $state(false);
    public showsCue = $state(false);
    public showsShimmer = $state(false);
    public dissolving = $state(false);
    public readonly progressHeight = `${DesignLayout.pageLoadingProgressHeight}px`;
    public readonly darkPeak = `${DesignOpacity.pageLoadingShimmerDark * 100}%`;
    public readonly lightPeak = `${DesignOpacity.pageLoadingShimmerLight * 100}%`;
    public readonly lightTint = `${DesignOpacity.pageLoadingShimmerLightTint * 100}%`;
    public readonly shimmerDuration = `${DesignMotion.pageLoadingShimmerMilliseconds}ms`;
    public readonly progressTransition = $derived(
        Timed.transitionStyle("transform", {
            duration: DesignMotion.loadingProgress.durationMilliseconds / 1000,
            ease: "easeOut",
        }),
    );
    public readonly progress = $derived(this.page ? (this.loads?.progress(this.page.id) ?? 0) : 0);
    public readonly label = $derived.by(() => {
        const address = this.page?.live.address;
        const host = address && URL.canParse(address) ? new URL(address).hostname : "";
        return host ? TextFormat.shared.format(PeekLabel.openingHost.text, [host]) : PeekLabel.openingPage.text;
    });
    public readonly accent = $derived.by(() => {
        if (!this.page) return undefined;
        const space = this.session.state.workspaces.get(this.page.workspaceId)?.spaces.get(this.page.spaceId);
        return space ? BrandColorStyle.css(this.session.paints.of(space).primary) : undefined;
    });

    // #endregion

    // #region Constructors

    public constructor(
        private readonly session: Session,
        private readonly source: PageLoadingSource,
    ) {
        $effect(() => this.ask());
        $effect(() => {
            const element = this.element;
            const pageId = this.source.hidden || this.hasFailure ? null : this.source.pageId;
            const answer = this.answer;
            const presentation = answer?.pageId === pageId ? answer.presentation : undefined;
            if (element) untrack(() => this.update(element, pageId, presentation));
        });
        $effect(() => {
            if (!this.steady.current) return;
            this.showsShimmer = false;
            if (untrack(() => this.dissolving)) this.reset();
        });
        $effect(() => () => this.reset());
    }

    // #endregion

    // #region Actions - Presentation

    private ask(): (() => void) | undefined {
        const pageId = this.source.pageId;
        if (!pageId || this.source.hidden || this.hasFailure || (!this.session.shell && !this.session.guests)) return;
        const question = PresentPageLoading({
            isPresented: true,
            hasFailure: false,
            hasCommittedDocument: this.committed,
            hasPainted: this.painted,
            isLoading: this.loading,
            hasPendingNavigation: this.pending,
        });
        let current = true;
        void this.session.core.query(question).then((presentation) => {
            if (current) this.answer = { pageId, presentation };
        });
        return () => {
            current = false;
        };
    }

    private update(element: HTMLElement, pageId: string | null, presentation: PageLoadingPresented | undefined): void {
        if (pageId !== this.currentPage) {
            this.reset();
            this.currentPage = pageId;
        }
        if (!presentation) return;
        if (presentation.waitsForPaint) {
            if (this.visible && !this.dissolving) return;
            this.reset();
            this.visible = true;
            this.cue = setTimeout(() => {
                this.showsCue = true;
                this.showsShimmer = !this.steady.current;
            }, DesignMotion.pageLoadingCueMilliseconds);
            return;
        }
        if (this.dissolving) return;
        if (!presentation.revealsDocument || !this.showsCue || this.steady.current) {
            this.reset();
            return;
        }
        this.dissolving = true;
        const { duration, css: easing } = Timed.of(motion.contentReveal);
        this.reveal = element.animate([{ opacity: 1 }, { opacity: 0 }], { duration, easing, fill: "forwards" });
        this.reveal.onfinish = () => this.reset();
    }

    private reset(): void {
        clearTimeout(this.cue);
        this.reveal?.cancel();
        this.reveal = undefined;
        this.visible = false;
        this.showsCue = false;
        this.showsShimmer = false;
        this.dissolving = false;
    }

    // #endregion
}
