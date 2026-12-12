import type { SpaceState } from "@ohm/contracts";

import { SpecialKey } from "../core/SpecialKey";
import { PointerHold } from "../shell/PointerHold";
import type { SpacePager } from "./SpacePager";

// #region Types

/** Temporary horizontal drag offset for one Space ohm. */
export interface SpaceDragOffset {
    readonly x: number;
    readonly y: number;
}

/** Reactive layout and callbacks the Space switcher exposes to its drag controller. */
export interface SpacePickerReorderingHost {
    readonly spaces: readonly SpaceState[];
    readonly lane: HTMLDivElement | undefined;
    readonly overflows: boolean;
    readonly segmentWidth: number;
    readonly canReorder: boolean;
    readonly pager: SpacePager;
    reorder(spaceIds: readonly string[]): void;
    scrolled(lane: HTMLElement): void;
    cancelReveal(): void;
}

interface SegmentBox {
    left: number;
    midX: number;
    readonly width: number;
    readonly minY: number;
    readonly maxY: number;
}

interface SpaceDrag {
    readonly sourceId: string;
    readonly targetId: string;
    readonly tx: number;
    readonly ty: number;
    readonly canDrop: boolean;
}

// #endregion

/**
 * Temporary horizontal drag reordering for Space ohms in the Space switcher,
 * matching the Mac's `OhmSpacePickerReordering` and `OhmSpaceIconPicker`:
 * lifts the dragged ohm, displaces neighbors, autoscrolls near lane edges,
 * and commits the new Space order on release.
 */
export class SpacePickerReordering {
    // #region Static Variables

    /** How far the pointer travels before a press lifts a Space ohm, as on the Mac. */
    private static readonly liftDistance = 4;

    /** How long a ohm ignores click activation after a drag finishes. */
    private static readonly activationQuietMs = 250;

    /** Vertical band above and below the ohm row within which release commits the drop. */
    private static readonly verticalDropTolerance = 24;

    /** Horizontal reach outside the lane where edge autoscroll still runs. */
    private static readonly autoscrollHorizontalMargin = 48;

    /** Vertical reach outside the lane where edge autoscroll still runs. */
    private static readonly autoscrollVerticalMargin = 24;

    /** Edge zone width that triggers autoscroll inside the lane. */
    private static readonly autoscrollMaxEdge = 24;

    /** Maximum pixels scrolled per animation frame at the lane's edge. */
    private static readonly autoscrollMaxStep = 6;

    private static readonly zeroOffset: SpaceDragOffset = { x: 0, y: 0 };

    // #endregion

    // #region Variables

    private readonly host: SpacePickerReorderingHost;
    private active = $state.raw<SpaceDrag | null>(null);
    private quietUntil = 0;
    private stopTracking: (() => void) | null = null;

    /** Whether a Space ohm is currently lifted and being dragged. */
    public get isDragging(): boolean {
        return this.active !== null;
    }

    /** Whether trailing click activation should be ignored right after a drag finished. */
    public get suppressesActivation(): boolean {
        return performance.now() < this.quietUntil;
    }

    // #endregion

    // #region Constructors

    /** Creates the drag-reordering controller for one Space switcher and cancels active drags on unmount. */
    public constructor(host: SpacePickerReorderingHost) {
        this.host = host;
        $effect(() => () => this.cancel());
    }

    // #endregion

    // #region Actions - Geometry

    /** Whether `spaceId` is the ohm currently lifted by the pointer. */
    public isLifted(spaceId: string): boolean {
        return this.active?.sourceId === spaceId;
    }

    /** How far `spaceId` moves during an active drag, matching `OhmSpacePickerReordering.offset`. */
    public offsetOf(spaceId: string): SpaceDragOffset {
        const drag = this.active;
        if (!drag) return SpacePickerReordering.zeroOffset;
        if (spaceId === drag.sourceId) return { x: drag.tx, y: drag.ty };
        const spaces = this.host.spaces;
        const source = spaces.findIndex((space) => space.id === drag.sourceId);
        const target = spaces.findIndex((space) => space.id === drag.targetId);
        const index = spaces.findIndex((space) => space.id === spaceId);
        if (source < 0 || target < 0 || index < 0) return SpacePickerReordering.zeroOffset;
        if (source < target && index > source && index <= target) return { x: -this.host.segmentWidth, y: 0 };
        if (source > target && index >= target && index < source) return { x: this.host.segmentWidth, y: 0 };
        return SpacePickerReordering.zeroOffset;
    }

    /** The CSS transform for `spaceId` while dragging, or undefined at rest. */
    public transformOf(spaceId: string): string | undefined {
        if (!this.active) return undefined;
        const offset = this.offsetOf(spaceId);
        const lifted = this.isLifted(spaceId);
        if (offset.x === 0 && offset.y === 0 && !lifted) return undefined;
        return `translate(${offset.x}px, ${offset.y}px)${lifted ? " scale(1.08)" : ""}`;
    }

    /** The CSS transform for the selection highlight while dragging, or undefined at rest. */
    public selectionTransform(selectedId: string): string | undefined {
        if (!this.active) return undefined;
        const offset = this.offsetOf(selectedId);
        const lifted = this.isLifted(selectedId);
        return `translate(${offset.x}px, ${offset.y}px)${lifted ? " scale(1.08)" : ""}`;
    }

    // #endregion

    // #region Actions - Dragging

    /** Begins tracking a primary pointer press on `space` to lift and reorder its ohm. */
    public press(space: SpaceState, event: PointerEvent): void {
        if (!this.host.canReorder || this.host.spaces.length < 2) return;
        if (!event.isPrimary || event.button !== 0) return;
        this.cancel();

        if (this.stopTracking) return;
        const pointerId = event.pointerId;
        const sourceId = space.id;
        const startX = event.clientX;
        const startY = event.clientY;
        let pointerX = startX;
        let pointerY = startY;
        let lifted = false;
        let scrollTranslation = 0;
        let boxes = new Map<string, SegmentBox>();
        let releaseHold: (() => void) | null = null;
        let scrollFrame: number | null = null;

        const update = (): void => {
            const sourceBox = boxes.get(sourceId);
            if (!sourceBox) return;
            const viewport = this.host.overflows && this.host.lane ? this.host.lane.getBoundingClientRect() : null;
            const proposedCenter = sourceBox.midX + pointerX - startX - scrollTranslation;
            const visibleCenter =
                viewport && viewport.width > 0
                    ? Math.min(
                          Math.max(proposedCenter, viewport.left + sourceBox.width / 2),
                          viewport.right - sourceBox.width / 2,
                      )
                    : proposedCenter;
            const tx = visibleCenter - sourceBox.midX;
            const ty = pointerY - startY;
            const canDrop =
                pointerY >= sourceBox.minY - SpacePickerReordering.verticalDropTolerance &&
                pointerY <= sourceBox.maxY + SpacePickerReordering.verticalDropTolerance;
            let targetId = sourceId;
            if (canDrop) {
                let bestDistance = Infinity;
                for (const candidate of this.host.spaces) {
                    const box = boxes.get(candidate.id);
                    if (!box) continue;
                    const distance = Math.abs(box.midX - visibleCenter);
                    if (distance < bestDistance) {
                        bestDistance = distance;
                        targetId = candidate.id;
                    }
                }
            }
            this.active = { sourceId, targetId, tx, ty, canDrop };
        };

        const stepAutoscroll = (): void => {
            scrollFrame = null;
            if (!lifted || !this.host.overflows || !this.host.lane) return;
            const viewport = this.host.lane.getBoundingClientRect();
            const step = this.autoscrollStep(pointerX, pointerY, viewport);
            if (step !== 0) {
                const before = this.host.lane.scrollLeft;
                const limit = this.host.lane.scrollWidth - this.host.lane.clientWidth;
                const next = Math.min(limit, Math.max(0, before + step));
                const delta = next - before;
                if (delta !== 0) {
                    this.host.lane.scrollLeft = next;
                    this.host.scrolled(this.host.lane);
                    scrollTranslation -= delta;
                    for (const box of boxes.values()) {
                        box.left -= delta;
                        box.midX -= delta;
                    }
                    update();
                }
            }
            scrollFrame = requestAnimationFrame(stepAutoscroll);
        };

        const finish = (commit: boolean): void => {
            const finalDrag = this.active;
            cleanup();
            if (lifted) {
                this.quietUntil = performance.now() + SpacePickerReordering.activationQuietMs;
                if (commit && finalDrag && finalDrag.canDrop && finalDrag.sourceId !== finalDrag.targetId) {
                    const order = this.draggedOrder(finalDrag.sourceId, finalDrag.targetId);
                    if (order) this.host.reorder(order);
                }
            }
        };

        const onMove = (move: PointerEvent): void => {
            if (move.pointerId !== pointerId) return;
            pointerX = move.clientX;
            pointerY = move.clientY;
            if (!lifted) {
                if (Math.hypot(pointerX - startX, pointerY - startY) < SpacePickerReordering.liftDistance) return;
                lifted = true;
                releaseHold = PointerHold.shared.take();
                this.host.pager.setLocked(true);
                this.host.cancelReveal();
                boxes = this.measureSegments();
                if (this.host.overflows) scrollFrame = requestAnimationFrame(stepAutoscroll);
            }
            update();
        };

        const onUp = (up: PointerEvent): void => {
            if (up.pointerId !== pointerId) return;
            if (lifted) {
                pointerX = up.clientX;
                pointerY = up.clientY;
                update();
            }
            finish(true);
        };
        const onCancel = (cancel: PointerEvent): void => {
            if (cancel.pointerId === pointerId) finish(false);
        };
        const onKeyDown = (keyEvent: KeyboardEvent): void => {
            if (SpecialKey.escape.matches(keyEvent)) {
                keyEvent.preventDefault();
                finish(false);
            }
        };

        const cleanup = (): void => {
            window.removeEventListener("pointermove", onMove);
            window.removeEventListener("pointerup", onUp);
            window.removeEventListener("pointercancel", onCancel);
            window.removeEventListener("keydown", onKeyDown, true);
            if (scrollFrame !== null) {
                cancelAnimationFrame(scrollFrame);
                scrollFrame = null;
            }
            releaseHold?.();
            releaseHold = null;
            if (lifted) this.host.pager.setLocked(false);
            this.active = null;
            if (this.stopTracking === cleanup) this.stopTracking = null;
        };

        this.stopTracking = cleanup;
        window.addEventListener("pointermove", onMove);
        window.addEventListener("pointerup", onUp);
        window.addEventListener("pointercancel", onCancel);
        window.addEventListener("keydown", onKeyDown, true);
    }

    /** Cancels any in-flight drag without committing a reorder. */
    public cancel(): void {
        this.stopTracking?.();
    }

    private measureSegments(): Map<string, SegmentBox> {
        const boxes = new Map<string, SegmentBox>();
        const lane = this.host.lane;
        if (!lane) return boxes;
        for (const element of lane.querySelectorAll<HTMLElement>(".space-segment[data-space-id]")) {
            const id = element.dataset.spaceId;
            if (!id) continue;
            const rect = element.getBoundingClientRect();
            boxes.set(id, {
                left: rect.left,
                midX: rect.left + rect.width / 2,
                width: rect.width,
                minY: rect.top,
                maxY: rect.bottom,
            });
        }
        return boxes;
    }

    /** Horizontal lane scroll near its edges, matching `OhmSpacePickerReordering.autoscrollStep`. */
    private autoscrollStep(pointerX: number, pointerY: number, viewport: DOMRect): number {
        if (viewport.width <= 0 || viewport.height <= 0) return 0;
        if (
            pointerX < viewport.left - SpacePickerReordering.autoscrollHorizontalMargin ||
            pointerX > viewport.right + SpacePickerReordering.autoscrollHorizontalMargin ||
            pointerY < viewport.top - SpacePickerReordering.autoscrollVerticalMargin ||
            pointerY > viewport.bottom + SpacePickerReordering.autoscrollVerticalMargin
        ) {
            return 0;
        }
        const edge = Math.min(SpacePickerReordering.autoscrollMaxEdge, viewport.width / 3);
        if (pointerX < viewport.left + edge) {
            return -SpacePickerReordering.autoscrollMaxStep * Math.min(1, (viewport.left + edge - pointerX) / edge);
        }
        if (pointerX > viewport.right - edge) {
            return SpacePickerReordering.autoscrollMaxStep * Math.min(1, (pointerX - viewport.right + edge) / edge);
        }
        return 0;
    }

    /** The Space order with `sourceId` moved to `targetId`'s slot, matching `BrowserStore.move(_:to:)`. */
    private draggedOrder(sourceId: string, targetId: string): string[] | null {
        const order = this.host.spaces.map((space) => space.id);
        const from = order.indexOf(sourceId);
        const to = order.indexOf(targetId);
        if (from < 0 || to < 0 || from === to) return null;
        order.splice(from, 1);
        order.splice(to, 0, sourceId);
        return order;
    }

    // #endregion
}
