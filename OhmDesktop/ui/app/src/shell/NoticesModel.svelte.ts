import { untrack } from "svelte";

import { UnavailableFeatureNotice } from "@ohm/contracts";
import { type OhmKernel, ShellEngineNoticeKind, type ShellTransport } from "@ohm/core-client";
import { motion } from "@ohm/design";

import { SpringAnimation } from "../animation/SpringAnimation";
import { Timed } from "../animation/Timed";
import { SpecialKey } from "../core/SpecialKey";
import { type WindowNotice, WindowNotices, type WindowNoticeSink } from "../WindowNotices";

// #region Types

/** The core and the host that can send this window an engine notice. */
export interface NoticeLayerSource {
    readonly shell: Pick<ShellTransport, "onNotice" | "onUnavailable"> | null;
    readonly core: OhmKernel;
}

/** A posted notice with the identity of this appearance on screen. */
type PresentedNotice = WindowNotice & { readonly id: number };

// #endregion

/**
 * The window's BrowserNoticeLayer. A new notice replaces the last one, which
 * leaves through its own dismissal transition.
 */
export class NoticesModel implements WindowNoticeSink {
    // #region Static Variables

    /** Shortest time a notice stays on screen, matching BrowserRootMetrics.noticeDuration. */
    private static readonly minimumDuration = 1400;

    /** Longest time a notice stays on screen, matching BrowserRootMetrics.noticeLongestDuration. */
    private static readonly longestDuration = 6000;

    /** Milliseconds per character of notice copy, matching BrowserNotice.duration. */
    private static readonly readingRate = 60;
    private static readonly dismissal = Timed.of(motion.dismissal);

    // #endregion

    // #region Variables

    /** The window's core and engine notice connection. */
    private readonly source: NoticeLayerSource;

    /** The document's notice source. */
    private readonly posted: WindowNotices;

    /** The current notice, if it hasn't been dismissed. */
    private shown = $state<PresentedNotice | null>(null);

    /** The identity to advance for the next appearance. */
    private next = 0;
    private timer: ReturnType<typeof setTimeout> | undefined;
    private deadline = 0;
    private remaining = 0;

    /** The current capsule and any that are leaving, drawn in the same slot. */
    public notices = $state.raw<readonly PresentedNotice[]>([]);
    public readonly announcementId = $derived(this.shown?.id);

    public get announcement(): string {
        const notice = this.shown;
        return notice && !notice.announcesFailure ? (notice.accessibilityLabel ?? notice.message) : "";
    }

    public get failure(): string {
        const notice = this.shown;
        return notice?.announcesFailure ? (notice.accessibilityLabel ?? notice.message) : "";
    }

    // #endregion

    // #region Constructors

    /** Hears notices over the window's lifetime and dismisses them after they've been read. */
    public constructor(source: NoticeLayerSource, posted: WindowNotices = WindowNotices.shared) {
        this.source = source;
        this.posted = posted;
        $effect(() => this.listen());
    }

    // #endregion

    // #region Actions - Presentation

    /** Presents the new capsule and sends its predecessor away on the same transaction. */
    public attach(element: HTMLElement, notice: PresentedNotice): () => void {
        const stop = untrack(() => this.watch(element, notice));
        const spring = new SpringAnimation(element);
        const hidden = [-(element.offsetHeight + (element.parentElement?.offsetTop ?? 0) + element.offsetTop), 0];
        const visible = [0, 1];
        let presented = false;
        let leaving = false;
        $effect(() => {
            const current = this.shown;
            const shown = current?.id === notice.id;
            const reduced = Timed.reducesMotion();
            untrack(() => {
                if (!shown && ((!presented && !leaving) || reduced)) {
                    this.remove(notice.id);
                    return;
                }
                if (presented === shown) {
                    if (reduced) spring.cancel();
                    return;
                }
                presented = shown;
                leaving = !shown;
                element.inert = leaving;
                const sampled = spring.sample();
                const target = shown ? visible : hidden;
                const resting = NoticesModel.frame(target);
                element.style.transform = resting.transform;
                element.style.opacity = String(resting.opacity);
                if (reduced) {
                    spring.cancel();
                    return;
                }
                const from = sampled?.pose ?? (shown ? hidden : visible);
                const remove = (): void => this.remove(notice.id);
                if (!current) {
                    spring.playTimed(
                        NoticesModel.dismissal,
                        from,
                        target,
                        NoticesModel.frame,
                        sampled?.velocity,
                        remove,
                    );
                    return;
                }
                spring.play(
                    motion.feedbackPresentation,
                    from,
                    target,
                    NoticesModel.frame,
                    sampled?.velocity,
                    shown ? undefined : remove,
                );
            });
        });
        return () => {
            stop();
            spring.cancel();
        };
    }

    private static frame([y, opacity]: readonly number[]): { transform: string; opacity: number } {
        return { transform: `translateY(${y}px)`, opacity };
    }

    private remove(id: number): void {
        this.notices = this.notices.filter((notice) => notice.id !== id);
    }

    /** Listens to the notice source and, where present, the native shell. */
    private listen(): () => void {
        const stop = this.posted.subscribe(this);
        const transport = this.source.shell;
        if (!transport) return () => this.stopListening(stop);
        transport.onNotice = (message, kind) =>
            this.show({ message, symbol: ShellEngineNoticeKind.named(kind).symbol });
        transport.onUnavailable = (feature) => void this.showUnavailable(feature);
        return () => {
            this.stopListening(stop);
            transport.onNotice = undefined;
            transport.onUnavailable = undefined;
        };
    }

    private stopListening(stop: () => void): void {
        stop();
        clearTimeout(this.timer);
    }

    /** Shows the core's answer for the feature number, including unknown features. */
    private async showUnavailable(feature: number): Promise<void> {
        const { notice } = await this.source.core.query(UnavailableFeatureNotice({ feature }));
        this.show({ message: notice.text, symbol: notice.symbol });
    }

    /** Puts away the notice when its key still matches. */
    public dismiss(key: string): void {
        if (this.shown?.key === key) this.hide();
    }

    /** Shows the notice with a new identity, allowing the previous one to leave. */
    public show(notice: WindowNotice): void {
        const shown = { ...notice, id: ++this.next };
        this.shown = shown;
        this.notices = [...this.notices, shown];
        this.remaining = this.durationOf(shown);
        this.schedule(shown.id);
    }

    /** Keeps the reading time while the pointer or keyboard is on the current capsule. */
    private watch(element: HTMLElement, notice: PresentedNotice): () => void {
        let hovered = element.matches(":hover");
        let focused = element.contains(element.ownerDocument.activeElement);
        let invoker: HTMLElement | null = null;
        const sync = (): void => {
            if (this.shown?.id !== notice.id) return;
            if (hovered || focused) {
                if (this.timer === undefined) return;
                this.remaining = Math.max(0, this.deadline - performance.now());
                clearTimeout(this.timer);
                this.timer = undefined;
                return;
            }
            if (this.timer === undefined) this.schedule(notice.id);
        };
        const enter = (): void => {
            hovered = true;
            sync();
        };
        const leave = (): void => {
            hovered = false;
            sync();
        };
        const focus = (event: FocusEvent): void => {
            if (!focused && event.relatedTarget instanceof HTMLElement) invoker = event.relatedTarget;
            focused = true;
            sync();
        };
        const blur = (event: FocusEvent): void => {
            focused = event.relatedTarget instanceof Node && element.contains(event.relatedTarget);
            sync();
        };
        const keyDown = (event: KeyboardEvent): void => {
            if (event.defaultPrevented || !SpecialKey.escape.matches(event) || this.shown?.id !== notice.id) return;
            event.preventDefault();
            event.stopPropagation();
            this.hide();
        };
        sync();
        element.addEventListener("pointerenter", enter);
        element.addEventListener("pointerleave", leave);
        element.addEventListener("focusin", focus);
        element.addEventListener("focusout", blur);
        element.addEventListener("keydown", keyDown);
        return () => {
            element.removeEventListener("pointerenter", enter);
            element.removeEventListener("pointerleave", leave);
            element.removeEventListener("focusin", focus);
            element.removeEventListener("focusout", blur);
            element.removeEventListener("keydown", keyDown);
            const previous = invoker;
            if (!previous?.isConnected) return;
            queueMicrotask(() => {
                if (element.ownerDocument.activeElement === element.ownerDocument.body)
                    previous.focus({ preventScroll: true });
            });
        };
    }

    /** Taking the action dismisses its notice before the action can post a replacement. */
    public perform(notice: PresentedNotice): void {
        if (this.shown?.id !== notice.id) return;
        this.hide();
        notice.action?.perform();
    }

    private hide(): void {
        clearTimeout(this.timer);
        this.timer = undefined;
        this.shown = null;
    }

    private schedule(id: number): void {
        clearTimeout(this.timer);
        this.deadline = performance.now() + this.remaining;
        this.timer = setTimeout(() => {
            if (this.shown?.id === id) this.hide();
        }, this.remaining);
    }

    private durationOf(notice: WindowNotice): number {
        if (notice.action) return NoticesModel.longestDuration;
        return Math.min(
            Math.max(NoticesModel.minimumDuration, notice.message.length * NoticesModel.readingRate),
            NoticesModel.longestDuration,
        );
    }

    // #endregion
}
