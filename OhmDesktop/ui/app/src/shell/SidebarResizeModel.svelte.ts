import { SidebarChromeLabel } from "@ohm/contracts";

import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import { SpecialKey } from "../core/SpecialKey";
import { CardSnapHold } from "./CardSnapHold";
import { PageResizeHold } from "./PageResizeHold";
import { PointerHold } from "./PointerHold";
import { SidebarLayout } from "./SidebarLayout";

/** The sidebar slot whose width the resize handle reads and updates. */
export interface SidebarResizeTarget {
    readonly width: number;
    resize(width: number): void;
    end(width: number): void;
}

/**
 * The sidebar resize handle's drag, keyboard stepping, and pointer/page holds,
 * matching the Mac's `BrowserSidebarResizeHandle` and
 * `BrowserSidebarResizeHandleMetrics`.
 */
export class SidebarResizeModel {
    // #region Static Variables

    /** The grip's hit width and arrow-key step in CSS pixels, matching `BrowserSidebarResizeHandleMetrics`. */
    public static readonly hitWidth = 16;

    /** How many pixels each arrow key press steps the sidebar width. */
    private static readonly step = 20;

    // #endregion

    // #region Variables

    private readonly appearance: WindowAppearance;
    private readonly target: SidebarResizeTarget;
    private draggingPointerId: number | null;
    private dragStartX: number;
    private dragStartWidth: number;
    private releasePointer: (() => void) | null;
    private releasePages: (() => void) | null;
    private latest: number;

    /** Whether a pointer drag is currently resizing the sidebar. */
    public active = $state(false);

    /** The accessible name for the resize separator. */
    public get label(): string {
        return SidebarChromeLabel.resizeSidebar.text;
    }

    /** The narrowest width the sidebar may take. */
    public get minimumWidth(): number {
        return SidebarLayout.widths.minimum;
    }

    /** The widest width the sidebar may take. */
    public get maximumWidth(): number {
        return SidebarLayout.widths.maximum;
    }

    /** The grip's hit width in CSS pixels. */
    public get hitWidth(): number {
        return SidebarResizeModel.hitWidth;
    }

    // #endregion

    // #region Constructors

    /** Drives resizing for `target` under `appearance`. */
    public constructor(appearance: WindowAppearance, target: SidebarResizeTarget) {
        this.appearance = appearance;
        this.target = target;
        this.draggingPointerId = null;
        this.dragStartX = 0;
        this.dragStartWidth = 0;
        this.releasePointer = null;
        this.releasePages = null;
        this.latest = 0;

        $effect.pre(() => {
            this.latest = this.target.width;
        });

        // A handle that unmounts mid-drag, as when the sidebar is put away, still settles the width it reached.
        $effect(() => () => this.dispose());
    }

    // #endregion

    // #region Actions - Resizing

    /** Begins a primary-button pointer drag from the handle's current width. */
    public begin(event: PointerEvent & { currentTarget: HTMLDivElement }): void {
        if (event.button !== 0 || this.draggingPointerId !== null) return;
        // The handle moves as the width changes, so the drag is measured from where it began.
        event.preventDefault();
        event.currentTarget.setPointerCapture(event.pointerId);
        this.releasePointer = PointerHold.shared.take();
        this.releasePages = PageResizeHold.take();
        this.draggingPointerId = event.pointerId;
        this.dragStartX = event.clientX;
        this.dragStartWidth = this.target.width;
        this.active = true;
    }

    /** Updates the sidebar width as the captured pointer moves. */
    public move(event: PointerEvent): void {
        if (this.draggingPointerId === null || event.pointerId !== this.draggingPointerId) return;
        this.resizeAt(event.clientX);
    }

    private resizeAt(x: number): void {
        const direction = this.appearance.current.sidebarOnRight ? -1 : 1;
        this.resize(this.dragStartWidth + (x - this.dragStartX) * direction);
    }

    /** Takes the pointer's final position before saving the width. */
    public finish(event: PointerEvent): void {
        if (this.draggingPointerId === null || event.pointerId !== this.draggingPointerId) return;
        this.resizeAt(event.clientX);
        this.endDrag();
    }

    /** Settles the last width when the system cancels or takes pointer capture away. */
    public cancel(event: PointerEvent): void {
        if (this.draggingPointerId === null || event.pointerId !== this.draggingPointerId) return;
        this.endDrag();
    }

    private endDrag(): void {
        const releaseCards = CardSnapHold.shared.take();
        this.releaseDrag();
        this.active = false;
        this.target.end(this.latest);
        releaseCards();
    }

    /** Steps the sidebar width on left or right arrow keys. */
    public keyDown(event: KeyboardEvent): void {
        const step = this.stepFor(event);
        if (step === 0) return;
        event.preventDefault();
        this.resize(this.target.width + (this.appearance.current.sidebarOnRight ? -step : step));
        this.target.end(this.latest);
    }

    private stepFor(event: KeyboardEvent): number {
        if (SpecialKey.rightArrow.matches(event)) return SidebarResizeModel.step;
        if (SpecialKey.leftArrow.matches(event)) return -SidebarResizeModel.step;
        return 0;
    }

    private resize(next: number): void {
        this.latest = SidebarLayout.clampWidth(next);
        this.target.resize(this.latest);
    }

    private releaseDrag(): void {
        const pointer = this.releasePointer;
        const pages = this.releasePages;
        this.draggingPointerId = null;
        this.releasePointer = null;
        this.releasePages = null;
        pointer?.();
        pages?.();
    }

    private dispose(): void {
        if (this.draggingPointerId === null) return;
        this.endDrag();
    }

    // #endregion
}
