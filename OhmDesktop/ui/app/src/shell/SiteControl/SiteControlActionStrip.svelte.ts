import {
    type Intent,
    MoveSiteControlTopAction,
    PlaceSiteControlTopAction,
    RemoveSiteControlTopAction,
    ResetSiteControlTopActions,
    type SiteControlAction,
    type SiteControlActionReading,
    SiteControlLabel,
    type SiteControlsContent,
} from "@ohm/contracts";
import { motion } from "@ohm/design";

import { SpringAnimation } from "../../animation/SpringAnimation";
import { ShortcutKeys } from "../../core/ShortcutKeys";
import { SpecialKey } from "../../core/SpecialKey";
import type { Session } from "../../Session";

// #region Types

interface ActionStripSource {
    readonly content: SiteControlsContent | null;
    readonly element: HTMLElement | undefined;
    readonly editing: boolean;
}

interface ActionLift {
    readonly pointer: number;
    readonly button: HTMLElement;
    readonly tracking: AbortController;
    readonly item: SiteControlActionReading;
    readonly source: number;
    readonly strip: HTMLElement;
    readonly bounds: DOMRect;
    readonly stride: number;
    readonly tile: DOMRect;
    readonly grabX: number;
    readonly grabY: number;
    readonly startX: number;
    readonly startY: number;
}

// #endregion

/** The row and drag shared by the root and SiteControlsActionSlots. */
export class SiteControlActionStrip {
    // #region Static Variables

    private static readonly travel = 4;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly view: ActionStripSource;
    private readonly springs = new WeakMap<HTMLElement, SpringAnimation>();
    private readonly shifts = new WeakMap<HTMLElement, number>();
    private lift = $state.raw<ActionLift | null>(null);
    private dragged = $state(false);
    private landing = $state<number | null>(null);
    private x = $state(0);
    private y = $state(0);
    private suppressClick = false;

    public selectedSlot = $state(0);

    public get slots(): readonly (SiteControlActionReading | null)[] {
        const content = this.view.content;
        if (!content) return [];
        const actions = content.actions;
        if (!this.view.editing) return actions;
        return Array.from({ length: content.navigation.actionList.maximumSlots }, (_, index) => actions[index] ?? null);
    }

    public get preview(): SiteControlActionReading | null {
        return this.dragged ? (this.lift?.item ?? null) : null;
    }

    public get previewWidth(): string | undefined {
        return this.lift ? `${this.lift.tile.width}px` : undefined;
    }

    public get previewTransform(): string {
        return `translate(${this.x}px, ${this.y}px)`;
    }

    public get canRemove(): boolean {
        return (this.view.content?.actions.length ?? 0) > 1;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session, view: ActionStripSource) {
        this.session = session;
        this.view = view;
    }

    // #endregion

    // #region Actions - Editing

    public help(item: SiteControlActionReading): string {
        const keys = this.keys(item);
        return keys ? `${item.title} (${keys})` : item.title;
    }

    public keys(item: SiteControlActionReading): string | null {
        return ShortcutKeys.menuText(item.keys);
    }

    public choiceName(item: SiteControlActionReading, rank: number): string {
        const place = SiteControlLabel.putInSlot.text
            .replace("%@", item.title)
            .replace("%@", String(this.selectedSlot + 1));
        return rank ? `${place}. ${SiteControlLabel.inSlot.text.replace("%@", String(rank))}` : place;
    }

    public rank(action: SiteControlAction): number {
        return (this.view.content?.actions.findIndex((item) => item.action === action) ?? -1) + 1;
    }

    public select(index: number): void {
        this.selectedSlot = index;
    }

    public replace(action: SiteControlAction, event: MouseEvent): void {
        if (this.activates(event)) void this.place(action);
    }

    public reset(): void {
        this.selectedSlot = 0;
        void this.send(ResetSiteControlTopActions());
    }

    public remove(action: SiteControlAction): void {
        this.selectedSlot = Math.min(this.selectedSlot, Math.max(0, (this.view.content?.actions.length ?? 1) - 2));
        void this.send(RemoveSiteControlTopAction({ action }));
    }

    /** Arrow keys reorder in the editor. Choosing a slot and action also works with Tab and Enter. */
    public keyDown(event: KeyboardEvent, item: SiteControlActionReading | null, index: number): void {
        if (this.cancelFromKey(event) || !this.view.editing || !item || event.defaultPrevented) return;
        const right = SpecialKey.rightArrow.matches(event);
        const left = SpecialKey.leftArrow.matches(event);
        if (!right && !left) return;
        const rtl = this.view.element?.matches(":dir(rtl)");
        const next = index + (right === !rtl ? 1 : -1);
        if (!this.view.content?.actions[next]) return;
        event.preventDefault();
        this.select(next);
        void this.send(MoveSiteControlTopAction({ action: item.action, index: next }));
    }

    public cancelFromKey(event: KeyboardEvent): boolean {
        if (event.defaultPrevented || !this.lift || !SpecialKey.escape.matches(event)) return false;
        event.preventDefault();
        this.cancel();
        return true;
    }

    private async place(action: SiteControlAction): Promise<void> {
        const slot = this.selectedSlot;
        if (!(await this.send(PlaceSiteControlTopAction({ action, slot })))) return;
        const count = this.view.content?.actions.length ?? 0;
        const max = this.view.content?.navigation.actionList.maximumSlots ?? 0;
        this.selectedSlot = slot + 1 < Math.min(Math.max(count, slot + 1) + 1, max) ? slot + 1 : 0;
    }

    private send(intent: Intent): Promise<boolean> {
        return this.session.core.sendQuietly(intent);
    }

    // #endregion

    // #region Actions - Dragging

    public begin(
        event: PointerEvent & { currentTarget: HTMLElement },
        item: SiteControlActionReading,
        source = -1,
    ): void {
        if (!event.isPrimary || event.button !== 0) return;
        this.cancel();
        this.suppressClick = false;
        const strip = this.view.element?.querySelector<HTMLElement>("[data-site-strip]");
        const first = strip?.querySelector<HTMLElement>("[data-site-slot]");
        if (!strip || !first) return;
        const bounds = strip.getBoundingClientRect();
        const tile = first.getBoundingClientRect();
        const button = event.currentTarget;
        const anchor = button.getBoundingClientRect();
        const gap = Number.parseFloat(getComputedStyle(strip).columnGap) || 0;
        const tracking = new AbortController();
        this.lift = {
            tracking,
            pointer: event.pointerId,
            button,
            item,
            source,
            strip,
            bounds,
            tile,
            stride: tile.width + gap,
            grabX: source < 0 ? tile.width / 2 : event.clientX - anchor.left,
            grabY: source < 0 ? tile.height / 2 : event.clientY - anchor.top,
            startX: event.clientX,
            startY: event.clientY,
        };
        const options = { capture: true, signal: tracking.signal };
        window.addEventListener("pointermove", (move) => this.move(move), options);
        window.addEventListener("pointerup", (release) => this.finish(release), options);
        window.addEventListener("pointercancel", (cancel) => this.cancel(cancel), options);
        window.addEventListener("blur", () => this.cancel(), options);
        button.setPointerCapture(event.pointerId);
    }

    private move(event: PointerEvent): void {
        const lift = this.lift;
        const panel = this.view.element;
        if (!lift || !panel || lift.pointer !== event.pointerId) return;
        if (
            !this.dragged &&
            Math.hypot(event.clientX - lift.startX, event.clientY - lift.startY) < SiteControlActionStrip.travel
        )
            return;
        this.dragged = true;
        const bounds = panel.getBoundingClientRect();
        this.x = event.clientX - bounds.left - lift.grabX;
        this.y = event.clientY - bounds.top - lift.grabY;
        const row = lift.bounds;
        const rtl = lift.strip.matches(":dir(rtl)");
        const distance = rtl ? row.right - event.clientX : event.clientX - row.left;
        const own = this.rank(lift.item.action) > 0;
        const count = this.view.content?.actions.length ?? 0;
        const last = Math.min(this.slots.length - 1, count - Number(own));
        const index = Math.min(last, Math.max(0, Math.floor(distance / lift.stride)));
        const landing =
            event.clientY >= row.top && event.clientY <= row.bottom && distance >= 0 && distance <= row.width
                ? index
                : null;
        if (landing === this.landing) return;
        this.landing = landing;
        this.project(lift, landing, rtl);
    }

    private finish(event: PointerEvent): void {
        const lift = this.lift;
        if (!lift || lift.pointer !== event.pointerId) return;
        this.move(event);
        const landing = this.landing;
        const dragged = this.dragged;
        this.cancel();
        if (!dragged) return;
        if (landing !== null && landing !== lift.source) {
            void this.send(MoveSiteControlTopAction({ action: lift.item.action, index: landing }));
            return;
        }
        if (landing === null && lift.source >= 0 && this.canRemove) this.remove(lift.item.action);
    }

    public cancel(event?: PointerEvent): void {
        const lift = this.lift;
        if (!lift || (event && event.pointerId !== lift.pointer)) return;
        this.suppressClick = this.dragged;
        lift.tracking.abort();
        this.lift = null;
        this.dragged = false;
        this.landing = null;
        this.project(lift, null, false);
        if (lift.button.hasPointerCapture(lift.pointer)) lift.button.releasePointerCapture(lift.pointer);
    }

    /** The release that completed or canceled a drag must not activate its source. */
    public activates(event: MouseEvent): boolean {
        return event.detail === 0 || !this.suppressClick;
    }

    public carries(item: SiteControlActionReading | null): boolean {
        return !!item && this.dragged && this.lift?.source !== -1 && this.lift?.item.action === item.action;
    }

    private project(lift: ActionLift, to: number | null, rtl: boolean): void {
        const from = this.rank(lift.item.action) - 1;
        const stride = rtl ? -lift.stride : lift.stride;
        const count = this.view.content?.actions.length ?? 0;
        const slots = lift.strip.querySelectorAll<HTMLElement>("[data-site-slot]");
        slots.forEach((slot, index) => {
            const forward = from >= 0 && index > from && to !== null && index <= to;
            const backward =
                index < count && index !== from && to !== null && index >= to && (from < 0 || index < from);
            const shift = forward ? -stride : backward ? stride : 0;
            this.shift(slot, shift);
        });
    }

    private shift(slot: HTMLElement, offset: number): void {
        const resting = this.shifts.get(slot) ?? 0;
        if (resting === offset) return;
        const spring = this.springs.get(slot) ?? new SpringAnimation(slot);
        const state = spring.sample();
        this.springs.set(slot, spring);
        this.shifts.set(slot, offset);
        slot.style.translate = `${offset}px`;
        spring.play(
            motion.dragSource,
            state?.pose ?? [resting],
            [offset],
            ([x]) => ({ translate: `${x}px` }),
            state?.velocity,
        );
    }

    // #endregion
}
