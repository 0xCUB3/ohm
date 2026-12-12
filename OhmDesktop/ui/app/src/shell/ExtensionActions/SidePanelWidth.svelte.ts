import { DesignLayout } from "@ohm/contracts";

import { SpecialKey } from "../../core/SpecialKey";
import { PageResizeHold } from "../PageResizeHold";
import { SplitColumnLayout } from "../SplitColumnLayout";

// #region Types

interface PanelResize {
    readonly handle: HTMLDivElement;
    readonly pointer: number;
    readonly x: number;
    readonly width: number;
    readonly direction: number;
    readonly releasePages: () => void;
    readonly current: number;
}

// #endregion

/** The trailing column's local width, as in BrowserSplitPanelLayout. */
export class SidePanelWidth {
    // #region Static Variables

    public static readonly minimum = DesignLayout.sidePanelMinimum.points;
    public static readonly maximum = DesignLayout.sidePanelMaximum.points;

    // #endregion

    // #region Variables

    private requested = $state(DesignLayout.sidePanelWidth.points);
    private drag = $state.raw<PanelResize | null>(null);

    public get active(): boolean {
        return this.drag !== null;
    }

    // #endregion

    // #region Constructors

    public constructor() {
        $effect(() => () => this.end());
    }

    // #endregion

    // #region Actions - Layout

    /** The widest the panel can be without crowding the page columns. */
    public available(rowWidth: number, members: number): number {
        const remaining = rowWidth - (SplitColumnLayout.minimum + SplitColumnLayout.gap) * members;
        return Math.max(0, Math.min(SidePanelWidth.maximum, remaining));
    }

    /** The panel yields space before reducing any page column below its floor. */
    public resolved(available: number): number {
        return Math.min(this.drag?.current ?? this.requested, available);
    }

    // #endregion

    // #region Actions - Resizing

    public begin(event: PointerEvent & { currentTarget: HTMLDivElement }, width: number): void {
        if (this.drag || event.button !== 0) return;
        const handle = event.currentTarget;
        handle.focus({ preventScroll: true });
        handle.setPointerCapture(event.pointerId);
        this.drag = {
            handle,
            pointer: event.pointerId,
            x: event.clientX,
            width,
            direction: handle.matches(":dir(rtl)") ? -1 : 1,
            releasePages: PageResizeHold.take(),
            current: width,
        };
        event.preventDefault();
        event.stopPropagation();
    }

    public move(event: PointerEvent): void {
        const drag = this.drag;
        if (drag?.pointer !== event.pointerId) return;
        const current = this.clamped(drag.width + (drag.x - event.clientX) * drag.direction);
        if (drag.current !== current) this.drag = { ...drag, current };
    }

    public finish(event: PointerEvent): void {
        if (this.drag?.pointer !== event.pointerId) return;
        this.move(event);
        this.requested = this.drag.current;
        this.end();
    }

    public cancel(event: PointerEvent): void {
        if (this.drag?.pointer === event.pointerId) this.end();
    }

    public step(event: KeyboardEvent & { currentTarget: HTMLElement }, width: number): void {
        if (this.drag && SpecialKey.escape.matches(event)) {
            event.preventDefault();
            this.end();
            return;
        }
        const direction = Number(SpecialKey.leftArrow.matches(event)) - Number(SpecialKey.rightArrow.matches(event));
        if (!direction) return;
        event.preventDefault();
        const reading = event.currentTarget.matches(":dir(rtl)") ? -1 : 1;
        this.requested = this.clamped(width + reading * direction * SplitColumnLayout.keyboardStep);
    }

    /** Releases an in-progress resize if its row replaces the divider. */
    public attached(handle: HTMLDivElement): () => void {
        return () => {
            if (this.drag?.handle === handle) this.end();
        };
    }

    private clamped(width: number): number {
        return Math.max(SidePanelWidth.minimum, Math.min(width, SidePanelWidth.maximum));
    }

    private end(): void {
        const drag = this.drag;
        if (!drag) return;
        this.drag = null;
        if (drag.handle.hasPointerCapture(drag.pointer)) drag.handle.releasePointerCapture(drag.pointer);
        requestAnimationFrame(drag.releasePages);
    }

    // #endregion
}
