import { untrack } from "svelte";
import type { Attachment } from "svelte/attachments";

import { DesignMotion } from "@ohm/contracts";

import { Timed } from "../animation/Timed";

// #region Types

interface ScrollMetrics {
    readonly offset: number;
    readonly content: number;
    readonly viewport: number;
}

// #endregion

/**
 * Tracks a sidebar tab list's native scroll activity and jump button, as the
 * Mac's `SidebarScrollAffordance` does on a pointer shell.
 */
export class SidebarScrollAffordanceModel {
    // #region Variables

    private metrics: ScrollMetrics;
    private scrolling: boolean;

    /** The overlay element that shares its parent with the scrollable `.tab-list`. */
    public layer: HTMLDivElement | null;

    // #endregion

    // #region Constructors

    /** Begins observing the sibling tab list once `layer` mounts. */
    public constructor() {
        this.layer = $state<HTMLDivElement | null>(null);
        this.metrics = $state.raw<ScrollMetrics>({ offset: 0, content: 0, viewport: 0 });
        this.scrolling = $state(false);
        $effect(() => this.observe());
    }

    // #endregion

    // #region Actions - Scrolling

    /** Keeps a Space's offset while its list is outside the pager's mounted pages. */
    public static remember(positions: Map<string, number>, spaceId: string): Attachment<HTMLDivElement> {
        return (element) => {
            const offset = positions.get(spaceId);
            let restore: ResizeObserver | undefined;
            if (offset !== undefined) {
                if (element.clientHeight > 0) {
                    element.scrollTop = offset;
                } else {
                    // The pager can mount a neighbor before it gives the list a viewport.
                    restore = new ResizeObserver(() => {
                        if (element.clientHeight === 0) return;
                        element.scrollTop = offset;
                        restore?.disconnect();
                    });
                    restore.observe(element);
                }
            }
            const save = (): void => {
                // A page leaving the strip can lose its layout before it unmounts.
                if (element.clientHeight === 0 || element.closest(".space-page[aria-hidden]")) return;
                if (element.scrollTop > 0) positions.set(spaceId, element.scrollTop);
                else positions.delete(spaceId);
            };
            element.addEventListener("scroll", save, { passive: true });
            return () => {
                restore?.disconnect();
                element.removeEventListener("scroll", save);
            };
        };
    }

    /** Whether the "Show more tabs" bubble should be shown while `dragging` is false. */
    public showsBubble(dragging: boolean): boolean {
        const moreBelow = this.metrics.content > this.metrics.offset + this.metrics.viewport + 1;
        return moreBelow && !this.scrolling && !dragging;
    }

    /** Scrolls the tab list down by most of a viewport height, eased smoothly unless Reduce Motion is set. */
    public scrollDown(): void {
        const element = this.list();
        if (!element) return;
        // The native scroll lets a wheel, touchpad or scrollbar drag take over.
        element.scrollBy({
            top: element.clientHeight * DesignMotion.sidebarScrollPageShare,
            behavior: Timed.reducesMotion() ? "instant" : "smooth",
        });
    }

    private list(): HTMLElement | null {
        return this.layer?.parentElement?.querySelector<HTMLElement>(":scope > .tab-list") ?? null;
    }

    private measure(element: HTMLElement): void {
        const next: ScrollMetrics = {
            offset: element.scrollTop,
            content: element.scrollHeight,
            viewport: element.clientHeight,
        };
        const current = this.metrics;
        if (current.offset !== next.offset || current.content !== next.content || current.viewport !== next.viewport) {
            this.metrics = next;
        }
    }

    private observe(): (() => void) | undefined {
        const element = this.list();
        if (!element) return undefined;
        return untrack(() => {
            const sized = (): ScrollMetrics => ({
                offset: element.scrollTop,
                content: element.scrollHeight,
                viewport: element.clientHeight,
            });
            let last = sized();
            let idle = 0;
            const onScroll = (): void => {
                // A list that only grew or shrank moved without anyone scrolling it.
                const moved = element.scrollHeight === last.content && element.clientHeight === last.viewport;
                last = sized();
                if (moved) {
                    this.scrolling = true;
                    clearTimeout(idle);
                }
                this.measure(element);
            };
            const onScrollEnd = (): void => {
                clearTimeout(idle);
                idle = window.setTimeout(() => {
                    this.scrolling = false;
                }, DesignMotion.sidebarScrollIdleMilliseconds);
            };
            // A list that grew or shrank where it stands is the size the next scroll starts from;
            // one the change moved keeps the size before, so that move is not taken for a scroll.
            const laidOut = (): void => {
                if (element.scrollTop === last.offset) last = sized();
                this.measure(element);
            };
            element.addEventListener("scroll", onScroll, { passive: true });
            element.addEventListener("scrollend", onScrollEnd, { passive: true });
            const observer = new ResizeObserver(laidOut);
            observer.observe(element);
            const rows = new MutationObserver(laidOut);
            rows.observe(element, { childList: true, subtree: true, attributes: true, attributeFilter: ["class"] });
            this.measure(element);
            return (): void => {
                element.removeEventListener("scroll", onScroll);
                element.removeEventListener("scrollend", onScrollEnd);
                observer.disconnect();
                rows.disconnect();
                clearTimeout(idle);
            };
        });
    }

    // #endregion
}
