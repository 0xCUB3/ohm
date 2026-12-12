import { tick } from "svelte";

import { SpecialKey } from "../core/SpecialKey";
import { PageResizeHold } from "./PageResizeHold";
import { PointerHold } from "./PointerHold";
import type { SpaceCards } from "./SpaceCards";
import { SplitColumnLayout } from "./SplitColumnLayout";
import type { WindowSplitColumns } from "./WindowSplitColumns";

// #region Types

interface DividerPress {
    readonly index: number;
    readonly handle: HTMLElement;
    readonly pointerId: number;
    readonly start: number;
    readonly rowWidth: number;
    readonly widths: readonly number[];
    readonly direction: number;
    readonly scale: number;
    readonly releasePointer: () => void;
    readonly releasePages: () => void;
    readonly cancelOnEscape: (event: KeyboardEvent) => void;
    position: number;
    drawnPixels: number;
    frame: number | null;
    finishing: boolean;
}

interface WidthSave {
    readonly groupId: string;
    readonly members: readonly string[];
    readonly shares: readonly number[];
}

// #endregion

/** The on-screen width transaction of a row and its ordered split members. */
export class SplitDividerDraft {
    // #region Variables

    private readonly saving: WindowSplitColumns;
    private readonly memberRowWidth: () => number;
    private cards: SpaceCards | null;
    private press: DividerPress | null;
    private pending: WidthSave | null;
    private savingNow: WidthSave | null;
    private drawn: WidthSave | null;

    /** The pressed divider, while the pointer owns it. */
    public active: number | null;

    /** The adjacent widths following the pointer, before any shares are saved. */
    public liveWidths = $state.raw<readonly number[] | null>(null);

    /** The release publishes the same width the drag is already showing. */
    public committingPointer = $state(false);

    // #endregion

    // #region Constructors

    /** Keeps local widths for a row and commits them through its window. */
    public constructor(saving: WindowSplitColumns, memberRowWidth: () => number) {
        this.saving = saving;
        this.memberRowWidth = memberRowWidth;
        this.cards = null;
        this.press = null;
        this.pending = null;
        this.savingNow = null;
        this.drawn = $state.raw<WidthSave | null>(null);
        this.active = $state<number | null>(null);
        $effect(() => () => this.dispose());
    }

    // #endregion

    // #region Actions - Drawing

    /** The current draft, if it still belongs to these cards in this order. */
    public sharesFor(cards: SpaceCards): readonly number[] | null {
        const drawn = this.drawn;
        return drawn && drawn.groupId === cards.groupId && SplitColumnLayout.sameMembers(drawn.members, cards.tabIds)
            ? drawn.shares
            : null;
    }

    /** Reconciles a new publication with the split the gesture began from. */
    public update(cards: SpaceCards): void {
        const before = this.cards;
        if (before === cards) return;
        if (before && (before.groupId !== cards.groupId || !SplitColumnLayout.sameMembers(before.tabIds, cards.tabIds)))
            this.dispose();
        this.cards = cards;
    }

    /** Gives up the divider when its viewport or input ownership changes mid-press. */
    public reconcileViewport(width: number, interactive: boolean): void {
        const press = this.press;
        if (press && (!interactive || press.rowWidth !== width)) this.finish(press, press.start);
    }

    private dispose(): void {
        this.endPress();
        this.liveWidths = null;
        this.cards = null;
        this.pending = null;
        this.savingNow = null;
        this.drawn = null;
    }

    // #endregion

    // #region Actions - Pointer

    /** Starts from the floor-resolved drawing at the moment the divider is grabbed. */
    public begin(index: number, event: PointerEvent & { currentTarget: HTMLElement }): void {
        const cards = this.cards;
        const handle = event.currentTarget;
        const row = handle.closest<HTMLElement>(".page-columns");
        if (!cards?.groupId || !row || event.button !== 0 || this.press || index >= cards.tabIds.length - 1) return;
        const rowWidth = this.memberRowWidth();
        if (SplitColumnLayout.budget(rowWidth, cards.tabIds.length) <= SplitColumnLayout.minimum * cards.tabIds.length)
            return;
        event.preventDefault();
        event.stopPropagation();
        handle.focus({ preventScroll: true });
        handle.setPointerCapture(event.pointerId);
        const cancelOnEscape = (key: KeyboardEvent): void => {
            if (!SpecialKey.escape.matches(key)) return;
            key.preventDefault();
            key.stopImmediatePropagation();
            this.cancel();
        };
        window.addEventListener("keydown", cancelOnEscape, true);
        const direction = row.matches(":dir(rtl)") ? -1 : 1;
        this.press = {
            index,
            handle,
            pointerId: event.pointerId,
            start: event.clientX,
            rowWidth,
            widths: SplitColumnLayout.widths(rowWidth, this.sharesFor(cards) ?? cards.shares),
            direction,
            scale: window.devicePixelRatio,
            releasePointer: PointerHold.shared.take(),
            releasePages: PageResizeHold.take(),
            cancelOnEscape,
            position: event.clientX,
            drawnPixels: 0,
            frame: null,
            finishing: false,
        };
        this.active = index;
    }

    /** Retains the latest pointer position for the column row's next frame. */
    public move(event: PointerEvent): void {
        const press = this.press;
        if (!press || press.finishing || event.pointerId !== press.pointerId) return;
        press.position = event.clientX;
        this.scheduleFrame(press);
    }

    /** Applies any final travel and commits one write. */
    public release(event: PointerEvent): void {
        const press = this.press;
        if (press && !press.finishing && event.pointerId === press.pointerId) this.finish(press, event.clientX);
    }

    /** Puts the gesture back on pointer cancellation or unexpected loss of capture. */
    public cancel(event?: PointerEvent): void {
        const press = this.press;
        if (!press || press.finishing || (event && event.pointerId !== press.pointerId)) return;
        this.finish(press, press.start);
    }

    private finish(press: DividerPress, position: number): void {
        press.finishing = true;
        press.position = position;
        this.scheduleFrame(press);
    }

    private scheduleFrame(press: DividerPress): void {
        press.frame ??= requestAnimationFrame(() => this.drawFrame(press));
    }

    private drawFrame(press: DividerPress): void {
        press.frame = null;
        // Move the shared boundary by whole device pixels, keeping both columns above their floor.
        const { index, scale, widths } = press;
        const travel = (press.position - press.start) * press.direction;
        const minimum = SplitColumnLayout.minimum;
        const pixels = Math.min(
            Math.floor((widths[index + 1] - minimum) * scale),
            Math.max(Math.ceil((minimum - widths[index]) * scale), Math.round(travel * scale)),
        );
        const delta = pixels / scale;
        if (!press.finishing) {
            if (pixels !== press.drawnPixels) {
                press.drawnPixels = pixels;
                this.liveWidths = SplitColumnLayout.resize(widths, index, delta);
            }
            return;
        }
        const cards = this.cards;
        const final = cards && this.adjusted(cards, widths, index, delta);
        this.committingPointer = true;
        this.endPress();
        this.liveWidths = null;
        if (final) this.save(final);
        else this.drawn = this.pending ?? this.savingNow;
        void tick().then(() => {
            this.committingPointer = false;
        });
    }

    private endPress(): void {
        const press = this.press;
        if (!press) return;
        this.press = null;
        this.active = null;
        if (press.frame !== null) cancelAnimationFrame(press.frame);
        window.removeEventListener("keydown", press.cancelOnEscape, true);
        if (press.handle.hasPointerCapture(press.pointerId)) press.handle.releasePointerCapture(press.pointerId);
        press.releasePointer();
        press.releasePages();
    }

    // #endregion

    // #region Actions - Stepping and saving

    /** Draws one key step from the widths on screen, coalescing saves while one is in flight. */
    public step(index: number, event: KeyboardEvent & { currentTarget: HTMLElement }): void {
        const cards = this.cards;
        const row = event.currentTarget.closest<HTMLElement>(".page-columns");
        const move = SpecialKey.rightArrow.matches(event) ? 1 : SpecialKey.leftArrow.matches(event) ? -1 : 0;
        if (!cards?.groupId || !row || this.press || !move || index >= cards.tabIds.length - 1) return;
        event.preventDefault();
        const width = this.memberRowWidth();
        if (SplitColumnLayout.budget(width, cards.tabIds.length) <= SplitColumnLayout.minimum * cards.tabIds.length)
            return;
        const direction = row.matches(":dir(rtl)") ? -1 : 1;
        const widths = SplitColumnLayout.widths(width, this.sharesFor(cards) ?? cards.shares);
        const next = this.adjusted(cards, widths, index, move * direction * SplitColumnLayout.keyboardStep);
        if (next) this.save(next);
    }

    private adjusted(cards: SpaceCards, widths: readonly number[], index: number, delta: number): WidthSave | null {
        if (!cards.groupId || !delta) return null;
        const next = SplitColumnLayout.resize(widths, index, delta);
        const budget = widths.reduce((sum, width) => sum + width, 0);
        const baseline = widths.map((width) => width / budget);
        const shares = next.map((width) => width / budget);
        if (!SplitColumnLayout.sharesDiffer(baseline, shares)) return null;
        return { groupId: cards.groupId, members: cards.tabIds, shares };
    }

    private save(next: WidthSave): void {
        this.drawn = next;
        this.pending = next;
        void this.flush();
    }

    private async flush(): Promise<void> {
        const queued = this.pending;
        if (!queued || this.savingNow) return;
        this.savingNow = queued;
        this.pending = null;
        try {
            await this.saving.save(queued.groupId, queued.members, queued.shares);
            await tick();
        } finally {
            if (this.savingNow === queued) {
                this.savingNow = null;
                if (this.drawn === queued && !this.press) this.drawn = this.pending;
                void this.flush();
            }
        }
    }

    // #endregion
}
