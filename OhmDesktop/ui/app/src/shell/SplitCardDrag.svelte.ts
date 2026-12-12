import { tick, untrack } from "svelte";

import { SpecialKey } from "../core/SpecialKey";
import { PointerHold } from "./PointerHold";
import type { SpaceCards } from "./SpaceCards";
import { SplitColumnLayout } from "./SplitColumnLayout";
import type { WindowSplitColumns } from "./WindowSplitColumns";

// #region Types

/** Whether the current Space's row may pick up split cards. */
export interface SplitCardDragContext {
    readonly spaceId: string;
    readonly enabled: boolean;
}

interface SplitCardPress {
    readonly cards: SpaceCards;
    readonly spaceId: string;
    readonly width: number;
    readonly origin: number;
    readonly centers: readonly number[];
    readonly step: number;
    readonly direction: number;
    readonly startX: number;
    readonly startY: number;
    readonly bounds: DOMRect;
    readonly endInput: () => void;
    readonly restoreFocus: () => void;
    readonly letGo: () => void;
}

// #endregion

/** A window-local preview that keeps the real page surfaces mounted while a card moves. */
export class SplitCardDrag {
    // #region Static Variables

    private static readonly mouse = "mouse";
    private static readonly columns = ":scope > .page-column[data-tab-id]";
    private static readonly grip = ".split-card-grip";

    // #endregion

    // #region Variables

    private readonly split: WindowSplitColumns;
    private readonly context: () => SplitCardDragContext | undefined;
    private readonly cards: () => SpaceCards;
    private readonly rowWidth: () => number;
    private press = $state.raw<SplitCardPress | null>(null);
    private index = $state(0);
    private x = $state(0);
    private y = $state(0);

    public get active(): boolean {
        return this.press !== null;
    }

    /** The slot the neighbours are making room for during this drag. */
    public get gapIndex(): number | null {
        return this.active ? this.index : null;
    }

    // #endregion

    // #region Constructors

    /** Ties a gesture to the Space and ordered membership that began it. */
    public constructor(
        split: WindowSplitColumns,
        context: () => SplitCardDragContext | undefined,
        cards: () => SpaceCards,
        rowWidth: () => number,
    ) {
        this.split = split;
        this.context = context;
        this.cards = cards;
        this.rowWidth = rowWidth;
        $effect.pre(() => {
            const context = this.context();
            const cards = this.cards();
            const width = this.rowWidth();
            untrack(() => {
                const press = this.press;
                if (
                    press &&
                    (!context?.enabled ||
                        context.spaceId !== press.spaceId ||
                        width !== press.width ||
                        cards.groupId !== press.cards.groupId ||
                        SplitColumnLayout.sharesDiffer(cards.shares, press.cards.shares) ||
                        !SplitColumnLayout.sameMembers(cards.tabIds, press.cards.tabIds))
                ) {
                    this.finish(press);
                }
            });
        });
        $effect(() => () => {
            if (this.press) this.finish(this.press);
        });
    }

    // #endregion

    // #region Actions - Input

    /** Claims a grip press or the split shortcut's modifiers on shell-owned card chrome. */
    public begin(event: PointerEvent, row: HTMLDivElement): void {
        const context = this.context();
        const cards = this.cards();
        if (
            !context?.enabled ||
            !cards.groupId ||
            cards.tabIds.length < 2 ||
            PointerHold.shared.isHeld ||
            !event.isTrusted ||
            !event.isPrimary ||
            event.button !== 0 ||
            event.pointerType !== SplitCardDrag.mouse ||
            event.altKey ||
            event.metaKey ||
            !(event.target instanceof Element)
        )
            return;

        const modified = event.ctrlKey && event.shiftKey;
        if (!modified && (event.ctrlKey || event.shiftKey || !event.target.closest(SplitCardDrag.grip))) return;
        const column = event.target.closest<HTMLElement>(".page-column[data-tab-id]");
        if (!column || column.parentElement !== row || column.inert) return;
        const origin = cards.tabIds.indexOf(column.dataset.tabId ?? "");
        const mounted = Array.from(row.querySelectorAll<HTMLElement>(SplitCardDrag.columns)).filter(
            (card) => !card.inert && cards.tabIds.includes(card.dataset.tabId ?? ""),
        );
        if (origin < 0 || mounted.length !== cards.tabIds.length || mounted[origin] !== column) return;
        if (!this.split.prepareMove()) return;

        const direction = row.matches(":dir(rtl)") ? -1 : 1;
        const frames = mounted.map((card) => card.getBoundingClientRect());
        const bounds = row.getBoundingClientRect();
        const left = Math.max(bounds.left, Math.min(...frames.map((frame) => frame.left)));
        const right = Math.min(bounds.right, Math.max(...frames.map((frame) => frame.right)));
        const pointerId = event.pointerId;
        const input = new AbortController();
        const options = { capture: true, signal: input.signal };
        const focused = document.activeElement;
        const press: SplitCardPress = {
            cards,
            spaceId: context.spaceId,
            width: this.rowWidth(),
            origin,
            centers: frames.map((frame) => (frame.left + frame.width / 2) * direction),
            step: column.offsetWidth + SplitColumnLayout.gap,
            direction,
            startX: event.clientX,
            startY: event.clientY,
            bounds: new DOMRect(left, bounds.top, right - left, bounds.height),
            endInput: () => {
                input.abort();
                if (row.hasPointerCapture(pointerId)) row.releasePointerCapture(pointerId);
            },
            restoreFocus: () => {
                void tick().then(() => {
                    if (document.activeElement === row && focused instanceof HTMLElement && focused.isConnected) {
                        focused.focus({ preventScroll: true });
                    }
                });
            },
            letGo: PointerHold.shared.take(),
        };
        this.index = origin;
        this.x = 0;
        this.y = 0;
        this.press = press;
        event.preventDefault();
        event.stopPropagation();
        row.setPointerCapture(pointerId);
        row.focus({ preventScroll: true });

        const cancel = (): void => this.finish(press);
        const cancelPointer = (next: PointerEvent): void => {
            if (next.pointerId === pointerId) cancel();
        };
        window.addEventListener(
            "pointermove",
            (next) => {
                if (next.pointerId !== pointerId) return;
                if (next.buttons & 1) this.update(press, next);
                else cancel();
            },
            options,
        );
        window.addEventListener(
            "pointerup",
            (next) => {
                if (next.pointerId === pointerId && next.button === 0) void this.drop(press, next);
            },
            options,
        );
        window.addEventListener("pointercancel", cancelPointer, options);
        row.addEventListener(
            "lostpointercapture",
            (lost) => {
                // When a guest hands input back with the button down, the window still gets the drag.
                if (!(lost.buttons & 1)) cancelPointer(lost);
            },
            options,
        );
        window.addEventListener(
            "keydown",
            (key) => {
                if (!SpecialKey.escape.matches(key)) return;
                key.preventDefault();
                key.stopImmediatePropagation();
                cancel();
            },
            options,
        );
        window.addEventListener("blur", cancel, options);
        window.addEventListener("resize", cancel, options);
        document.addEventListener(
            "visibilitychange",
            () => {
                if (document.hidden) cancel();
            },
            options,
        );
    }

    private update(press: SplitCardPress, event: PointerEvent): void {
        const { clientX, clientY } = event;
        this.x = clientX - press.startX;
        this.y = clientY - press.startY;
        const position = clientX * press.direction;
        // Compare against the neighbours' destination centres, so animation never changes the aim.
        this.index = press.centers.reduce(
            (passed, center, index) =>
                index !== press.origin && position > center + this.shift(press, index) ? passed + 1 : passed,
            0,
        );
    }

    private async drop(press: SplitCardPress, event: PointerEvent): Promise<void> {
        const { clientX, clientY } = event;
        const { left, right, top, bottom } = press.bounds;
        if (clientX < left || clientX >= right || clientY < top || clientY >= bottom) {
            this.finish(press);
            return;
        }
        this.update(press, event);
        const index = this.index;
        press.endInput();
        try {
            if (index !== press.origin) {
                await this.split.move(press.spaceId, press.cards, press.cards.tabIds[press.origin], index);
            }
        } finally {
            this.finish(press);
        }
    }

    private finish(press: SplitCardPress): void {
        if (this.press !== press) return;
        this.press = null;
        press.endInput();
        press.letGo();
        press.restoreFocus();
    }

    // #endregion

    // #region Actions - Layout

    /** The lifted card follows the pointer on top of the other columns. */
    public carries(index: number): boolean {
        return this.press?.origin === index;
    }

    /** Keep the carried card's slot in the row and open the destination visually. */
    public translation(index: number): string | undefined {
        const press = this.press;
        if (!press) return undefined;
        if (index === press.origin) return `${this.x}px ${this.y}px`;
        return `${this.shift(press, index) * press.direction}px`;
    }

    private shift(press: SplitCardPress, index: number): number {
        if (press.origin < index && index <= this.index) return -press.step;
        if (this.index <= index && index < press.origin) return press.step;
        return 0;
    }

    // #endregion
}
