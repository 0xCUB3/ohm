import { SvelteSet } from "svelte/reactivity";

import type { SidebarProjection } from "./VisibleSidebar.svelte";

// #region Types

/** The state a drag carries or a selection change replaces. */
export interface SidebarSelectionState {
    readonly items: ReadonlySet<string>;
    readonly anchor: string | null;
    readonly focused: string | null;
    readonly engaged: boolean;
    readonly rangeBase: ReadonlySet<string> | null;
}

// #endregion

/** A window's picks, endpoints and range, as in the Mac's BrowserTabMultiSelection. */
export class SidebarMultiSelection {
    // #region Variables

    private readonly marks: SvelteSet<string>;
    private basis: SidebarProjection | null;
    private selection: SidebarSelectionState;
    private changes: number;
    private engaged: boolean;

    /** The ordered units of the sidebar being drawn. */
    public get units(): readonly (readonly string[])[] {
        return this.basis?.units ?? [];
    }

    /** What the selection currently holds. */
    public get current(): SidebarSelectionState {
        return this.selection;
    }

    /** Advances with each user transition, so a late action cannot replace it. */
    public get revision(): number {
        return this.changes;
    }

    // #endregion

    // #region Constructors

    /** Starts with no selection and no presented units. */
    public constructor() {
        this.marks = new SvelteSet();
        this.basis = null;
        this.selection = $state.raw({ items: new Set(), anchor: null, focused: null, engaged: false, rangeBase: null });
        this.engaged = $state(false);
        this.changes = 0;
    }

    // #endregion

    // #region Actions - Reading

    /** Whether an engaged selection holds this item. */
    public contains(item: string): boolean {
        return this.marks.has(item) && this.engaged;
    }

    /**
     * Whether assistive technology hears this item as selected: one of the
     * picks while a selection is engaged, and otherwise the tab the window
     * shows. A shown tab outside the engaged picks is only the current page.
     */
    public announcesSelected(item: string, isShown: boolean): boolean {
        return this.engaged ? this.marks.has(item) : isShown;
    }

    /** The position of a tab, folder or split member, or minus one while it is hidden. */
    public position(item: string | null): number {
        return item === null ? -1 : (this.basis?.positions.get(item) ?? -1);
    }

    /** The engaged picks in visible order, when this item belongs to them. */
    public pickedWith(item: string): string[] | null {
        if (!this.contains(item) || this.position(item) < 0) return null;
        return this.units.flat().filter((candidate) => this.selection.items.has(candidate));
    }

    /** Whether the selection changed after an action captured it. */
    public changedSince(expected: number | null): boolean {
        return expected !== null && expected !== this.changes;
    }

    // #endregion

    // #region Actions - Selecting

    /** Selects one unit quietly, toggles it, or extends a range with the supplied modifiers. */
    public click(item: string, command: boolean, shift: boolean, active: string | null): void {
        const target = this.position(item);
        if (target < 0) return;
        const focused = this.units[target][0];
        let { anchor, rangeBase } = this.selection;
        if (shift && anchor === null) {
            const from = this.position(active);
            if (from >= 0) {
                anchor = this.units[from][0];
                rangeBase = null;
            }
        }
        const from = this.position(anchor);
        if (shift && from >= 0) {
            rangeBase ??= command ? this.selection.items : new Set<string>();
            const range = this.units.slice(Math.min(from, target), Math.max(from, target) + 1).flat();
            this.select({ items: new Set([...rangeBase, ...range]), anchor, focused, engaged: true, rangeBase });
            return;
        }
        const unit = this.units[target];
        const items = new Set(command ? this.selection.items : []);
        if (command && unit.every((member) => items.has(member))) {
            for (const member of unit) items.delete(member);
        } else {
            for (const member of unit) items.add(member);
        }
        this.select({ items, anchor: unit[0], focused, engaged: command || shift, rangeBase: null });
    }

    /** A plain arrow picks a unit and engages it immediately. */
    public selectForKeyboard(item: string): void {
        this.click(item, false, false, null);
        this.keep({ ...this.selection, engaged: true });
    }

    /** Selects all displayed units, in outline order. */
    public selectAll(units = this.units): void {
        this.select({
            items: new Set(units.flat()),
            anchor: units[0]?.[0] ?? null,
            focused: units.at(-1)?.[0] ?? null,
            engaged: true,
            rangeBase: null,
        });
    }

    /** Applies a change from a person, or a menu or drag whose revision still matches. */
    public select(next: SidebarSelectionState, expected: number | null = null): void {
        if (this.changedSince(expected)) return;
        this.keep(next);
        this.changes++;
    }

    /** Clears every pick and endpoint if the caller still owns the captured revision. */
    public clear(expected: number | null = null): void {
        this.select({ items: new Set(), anchor: null, focused: null, engaged: false, rangeBase: null }, expected);
    }

    /** Keeps only visible picks and repairs incomplete split units without advancing the user revision. */
    public reconcile(projection: SidebarProjection | null): void {
        if (this.basis === projection) return;
        this.basis = projection;
        const { items, anchor, focused, engaged, rangeBase } = this.selection;
        this.keep({
            items: this.reconciled(items),
            anchor: this.position(anchor) < 0 ? null : anchor,
            focused: this.position(focused) < 0 ? null : focused,
            engaged,
            rangeBase: rangeBase && this.reconciled(rangeBase),
        });
    }

    private reconciled(items: ReadonlySet<string>): Set<string> {
        const visible = new Set<string>();
        for (const unit of this.units) {
            if (unit.every((member) => items.has(member))) for (const member of unit) visible.add(member);
        }
        return visible;
    }

    private keep(next: SidebarSelectionState): void {
        for (const member of this.marks) if (!next.items.has(member)) this.marks.delete(member);
        for (const member of next.items) this.marks.add(member);
        this.engaged = next.engaged;
        this.selection = next;
    }

    // #endregion
}
