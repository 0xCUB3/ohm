import { motion, spacing } from "@ohm/design";

import type { PresenceOptions } from "../../animation/MotionTypes";
import type { MenuLayer, MenuPoint } from "./MenuLayer.svelte";
import type { MenuLine } from "./MenuLine";

/**
 * One open panel of the window's menu: the menu itself, or a submenu opened
 * from a row of the panel before it. It keeps the row the keys or the
 * pointer highlight, and places itself in the window: the menu where the
 * person asked for it, a submenu beside its row, either kept inside the
 * window's edges.
 */
export class MenuPanel {
    // #region Static Variables

    /** How far a panel keeps from the window's edges. */
    public static readonly margin = spacing.small;

    /** How far a submenu tucks under the panel it opens from, and rises above its row. */
    private static readonly overlap = spacing.extraSmall;
    private static readonly rise = spacing.extraSmall;

    // #endregion

    // #region Variables

    private readonly layer: MenuLayer;
    private aimOrigin: MenuPoint | null = null;
    private opensRight = true;

    /** Which panel this is, so a submenu opened from another row is placed anew. */
    public readonly key: number;

    public readonly lines: readonly MenuLine[];

    /** How deep the panel stands: the menu is 0, its submenus 1 and on. */
    public readonly depth: number;

    /** The row of the panel before it this one opened from, or null for the menu itself. */
    public readonly from: number | null;

    /** Whether a row of the panel shows whether it is on, which gives every row a column for the checkmark. */
    public readonly showsChecks: boolean;

    /** The row the keys or the pointer highlight, or -1 for none. */
    public highlighted = $state(-1);

    /** The panel's element while it is on screen. */
    public element: HTMLDivElement | null = null;

    /** The row the panel names to assistive technologies as the one the keys are on. */
    public get activeRowId(): string | undefined {
        return this.highlighted >= 0 ? this.rowId(this.highlighted) : undefined;
    }

    /** The owning menu item labels a submenu. */
    public get labelledBy(): string | undefined {
        return this.from === null ? undefined : this.layer.panels[this.depth - 1]?.rowId(this.from);
    }

    public get elementId(): string {
        return `ohm-menu-panel-${this.key}`;
    }

    /** The native menu's compositor fade, approximated with Ohm's content reveal timing. */
    public readonly presence: PresenceOptions = { pose: { opacity: 0 }, timing: motion.contentReveal };

    // #endregion

    // #region Constructors

    public constructor(
        layer: MenuLayer,
        key: number,
        lines: readonly MenuLine[],
        depth: number,
        from: number | null,
        highlightsFirst: boolean,
    ) {
        this.layer = layer;
        this.key = key;
        this.lines = lines;
        this.depth = depth;
        this.from = from;
        this.showsChecks = lines.some((line) => line.showsCheck);
        this.highlighted = highlightsFirst ? this.first() : -1;
    }

    // #endregion

    // #region Actions - Rows

    /** The id of row `index`, which a submenu finds its row by. */
    public rowId(index: number): string {
        return `${this.elementId}-row-${index}`;
    }

    public highlights(index: number): boolean {
        return this.highlighted === index;
    }

    /** Whether the submenu open beside the panel opened from row `index`. */
    public opens(index: number): boolean {
        return this.layer.panelAfter(this)?.from === index;
    }

    /** Links an expanded menu item to the open submenu it controls. */
    public submenuId(index: number): string | undefined {
        const submenu = this.layer.panelAfter(this);
        return submenu?.from === index ? submenu.elementId : undefined;
    }

    /** Highlights row `index`, keeping it in view. */
    public highlight(index: number): void {
        this.highlighted = index;
        document.getElementById(this.rowId(index))?.scrollIntoView({ block: "nearest" });
    }

    /** The first row the person can choose, or -1. */
    public first(): number {
        return this.choosableFrom(-1, 1);
    }

    /** The last row the person can choose, or -1. */
    public last(): number {
        return this.choosableFrom(this.lines.length, -1);
    }

    /** The row the down arrow moves to, wrapping past the end. */
    public following(): number {
        return this.choosableFrom(this.highlighted, 1);
    }

    /** The row the up arrow moves to, wrapping past the start; from nothing highlighted, the last. */
    public preceding(): number {
        return this.choosableFrom(this.highlighted < 0 ? this.lines.length : this.highlighted, -1);
    }

    /** The next row after the highlighted one whose title starts with `letter`, or -1. */
    public startingWith(letter: string): number {
        const count = this.lines.length;
        for (let offset = 1; offset <= count; offset++) {
            const index = (Math.max(this.highlighted, -1) + offset) % count;
            if (this.lines[index].startsWith(letter)) return index;
        }
        return -1;
    }

    private choosableFrom(from: number, step: number): number {
        const count = this.lines.length;
        for (let offset = 1; offset <= count; offset++) {
            const index = (from + step * offset + count * 2) % count;
            if (this.lines[index].isChoosable) return index;
        }
        return -1;
    }

    // #endregion

    // #region Actions - Pointer and Choosing

    public hover(index: number, event: PointerEvent): void {
        this.layer.hover(this, index, event);
        this.track(event);
    }

    /** Remembers where the pointer was on the row that owns the open submenu. */
    public track(event: PointerEvent): void {
        const from = this.layer.panelAfter(this)?.from;
        if (from === null || from === undefined || !(event.target instanceof Element)) return;
        const row = document.getElementById(this.rowId(from));
        if (row?.contains(event.target)) this.aimOrigin = { clientX: event.clientX, clientY: event.clientY };
    }

    /** Extends dwell while crossing rows along the path to a submenu's near edge. */
    public aimsAt(submenu: MenuPanel | undefined, pointer: PointerEvent): boolean {
        const origin = this.aimOrigin;
        const panel = submenu?.element;
        if (!origin || !panel || !submenu) return false;
        const edge = submenu.opensRight ? panel.offsetLeft : panel.offsetLeft + panel.offsetWidth;
        const run = edge - origin.clientX;
        if (run === 0) return false;
        const progress = (pointer.clientX - origin.clientX) / run;
        if (progress <= 0 || progress > 1) return false;
        const top = panel.offsetTop - spacing.small;
        const bottom = panel.offsetTop + panel.offsetHeight + spacing.small;
        const offset = pointer.clientY - origin.clientY;
        return offset >= (top - origin.clientY) * progress && offset <= (bottom - origin.clientY) * progress;
    }

    public choose(index: number): void {
        this.layer.choose(this, index);
    }

    /** The pointer left the panel: the innermost panel lets its highlight go. */
    public leave(): void {
        this.layer.leave(this);
    }

    /** Ends the menu with `line` chosen. */
    public finish(line: MenuLine): void {
        this.layer.finish(line);
    }

    /** Opens `lines` as a submenu beside row `index`. */
    public openSubmenu(index: number, lines: readonly MenuLine[], highlightsFirst: boolean): void {
        this.layer.openSubmenu(this, index, lines, highlightsFirst);
    }

    /** Closes the submenus opened deeper than this panel. */
    public closeDeeper(): void {
        this.layer.closeDeeper(this);
    }

    // #endregion

    // #region Actions - Placement

    /**
     * Sets the panel where it fits in the window and gives it the focus: the
     * menu at `origin`, a submenu beside its row in `parent`.
     */
    public arrange(origin: MenuPoint, parent: MenuPanel | null): void {
        const panel = this.element;
        if (!panel) return;
        const margin = MenuPanel.margin;
        const width = panel.offsetWidth;
        const room = innerHeight - margin * 2;
        const height = Math.min(panel.offsetHeight, room);
        if (panel.offsetHeight > room) panel.style.maxHeight = `${room}px`;
        const row = parent && this.from !== null ? document.getElementById(parent.rowId(this.from)) : null;
        const place =
            parent?.element && row
                ? this.besideRow(parent.element.getBoundingClientRect(), row.getBoundingClientRect(), width)
                : this.atPoint(origin, width, height);
        const left = Math.max(margin, Math.min(place.left, innerWidth - width - margin));
        const top = Math.max(margin, Math.min(place.top, innerHeight - height - margin));
        panel.style.left = `${left}px`;
        panel.style.top = `${top}px`;
        panel.focus({ preventScroll: true });
    }

    /**
     * Where the menu opens at `origin`: below and after it, or above or
     * before it where the window ends; a menu that ends at its point stands
     * before it.
     */
    private atPoint(origin: MenuPoint, width: number, height: number): { left: number; top: number } {
        const margin = MenuPanel.margin;
        const fitsAfter = !origin.endsAtPoint && origin.clientX + width <= innerWidth - margin;
        return {
            left: fitsAfter ? origin.clientX : origin.clientX - width,
            top: origin.clientY + height <= innerHeight - margin ? origin.clientY : origin.clientY - height,
        };
    }

    /** Where a submenu opens beside its row: after its panel, or before it where the window ends. */
    private besideRow(parent: DOMRect, row: DOMRect, width: number): { left: number; top: number } {
        const overlap = MenuPanel.overlap;
        this.opensRight = parent.right + width - overlap <= innerWidth - MenuPanel.margin;
        return {
            left: this.opensRight ? parent.right - overlap : parent.left - width + overlap,
            top: row.top - MenuPanel.rise,
        };
    }

    // #endregion
}
