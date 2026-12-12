import {
    type DropTargetList,
    SidebarListGap,
    SidebarSpaceTile,
    SidebarSplitSlot,
    SidebarTabCentre,
    TabPlacement,
} from "@ohm/contracts";
import { motion } from "@ohm/design";

import { SpringAnimation } from "../../animation/SpringAnimation";
import type { WindowAppearance } from "../../appearance/WindowAppearance.svelte";
import { SplitDropZone } from "../SplitDropZone";
import { SidebarElements } from "./SidebarElements";
import type { LiftItem } from "./SidebarLift.svelte";
import { SidebarLiftAim } from "./SidebarLiftAim";

// #region Types

/** The sidebar and practice surface whose DOM a lift may aim at. */
export interface SidebarLiftScope {
    readonly sidebar: HTMLElement | null;
    readonly practice: HTMLElement | null;
}

// #endregion

/** Measures the drawn rows, drop zones and room in the sidebar. */
export class SidebarLiftGeometry {
    // #region Static Variables

    private static readonly movingRows = ".sidebar-row, .split-card, .current-tabs-divider, .practice-saved-caption";
    private static readonly overshoot = 160;
    private static readonly gaps = new WeakMap<HTMLElement, SpringAnimation>();
    private static readonly listRows =
        ":scope > [data-row], :scope > .sidebar-outline > [data-row], :scope > .sidebar-outline > .folder-section > [data-row]";

    // #endregion

    // #region Actions - Geometry

    /**
     * Where the outermost moving rows are laid out, excluding scroll and the
     * translate that makes room for a lift.
     */
    public static layoutOf(
        page: Element | null | undefined,
    ): Map<HTMLElement, { readonly left: number; readonly top: number }> {
        const laid = new Map<HTMLElement, { left: number; top: number }>();
        for (const element of page?.querySelectorAll<HTMLElement>(SidebarLiftGeometry.movingRows) ?? []) {
            if (element.offsetParent === null || element.parentElement?.closest(SidebarLiftGeometry.movingRows))
                continue;
            laid.set(element, { left: element.offsetLeft, top: element.offsetTop });
        }
        return laid;
    }

    /** Where each outermost moving element of `page` is drawn now: its layout and its shift, as far as the shift has eased. */
    public static drawnOf(
        page: Element | null | undefined,
    ): Map<HTMLElement, { readonly left: number; readonly top: number }> {
        const drawn = new Map<HTMLElement, { left: number; top: number }>();
        for (const element of SidebarLiftGeometry.layoutOf(page).keys())
            drawn.set(element, element.getBoundingClientRect());
        return drawn;
    }

    /** Measures a folder or Space button before the core can change which Space is shown. */
    public static joinFrame(aim: SidebarLiftAim, scope: SidebarLiftScope): DOMRect | null {
        if (aim.spaceId)
            return scope.sidebar?.querySelector(`[data-space="${aim.spaceId}"]`)?.getBoundingClientRect() ?? null;
        if (aim.folderId && scope.sidebar) {
            const page = scope.sidebar.querySelector(".space-page:not([aria-hidden])") ?? scope.sidebar;
            const folder = SidebarLiftGeometry.landedRow(page, aim.folderId);
            if (folder) return SidebarLiftGeometry.resting(folder);
        }
        return null;
    }

    /** The drawn row, including a pinned tile or an unwrapped member of a split. */
    public static landedRow(page: Element | null, rowId: string): HTMLElement | null {
        const row = page?.querySelector<HTMLElement>(`[data-motion-tab="${rowId}"], [data-folder="${rowId}"]`);
        return row?.offsetParent ? row : null;
    }

    /** How far `element` is drawn from its layout now by its translate, eased as far as it has. */
    private static easedShift(element: Element): number {
        const translate = getComputedStyle(element).translate;
        return Number.parseFloat(translate.split(" ")[1] ?? "0") || 0;
    }

    /** How far `element`, or the row it is in, is drawn from where it rests, as far as its shift has eased. */
    private static shiftOf(element: Element): number {
        for (let node: Element | null = element; node; node = node.parentElement) {
            if (!node.matches(SidebarLiftGeometry.movingRows)) continue;
            const shift = SidebarLiftGeometry.easedShift(node);
            if (shift) return shift;
        }
        return 0;
    }

    /** Where `element` rests, the room a lift made taken back out. */
    public static resting(element: Element): DOMRect {
        const box = element.getBoundingClientRect();
        const shift = SidebarLiftGeometry.shiftOf(element);
        return shift ? new DOMRect(box.x, box.y - shift, box.width, box.height) : box;
    }

    /**
     * The room a lift makes: the lifted row's slot, or, for a lifted selection,
     * every carried row's slot together, each a row and the list's 2px gap, as
     * the Mac's batch height adds its rows up. A carried folder brings its
     * contents' height with it.
     */
    public static roomFor(
        item: LiftItem,
        page: Element | null | undefined,
        height: number,
        appearance: WindowAppearance,
    ): number {
        if (!page) return height + 2;
        const folderSlot = (id: string): number => {
            const row = page.querySelector<HTMLElement>(`[data-folder="${id}"]`);
            if (!row || row.offsetParent === null) return 0;
            const contents = page.querySelector<HTMLElement>(`[data-list-folder="${id}"]`);
            return row.offsetHeight + 2 + (contents && contents.offsetHeight > 0 ? contents.offsetHeight + 2 : 0);
        };
        const carried = item.carried;
        if (!carried) return item.kind.opensList ? folderSlot(item.id) || height + 2 : height + 2;
        let room = 0;
        for (const id of carried.tabIds) {
            const row = page.querySelector<HTMLElement>(`[data-row="${id}"], [data-before-tab="${id}"]`);
            if (row && row.offsetParent !== null && !row.closest(".pinned-grid"))
                room += row.offsetHeight + 2 * appearance.current.sidebarSpacing.factor;
        }
        for (const id of carried.folderIds) room += folderSlot(id);
        return room || height + 2;
    }

    /** Shifts `element` down by `room`, or back, on the drag-source spring. */
    public static shift(element: HTMLElement, room: number): void {
        const value = room ? `0px ${room}px` : "";
        if (element.style.translate === value) return;
        const spring = SidebarLiftGeometry.gaps.get(element) ?? new SpringAnimation(element);
        const from = spring.sample();
        const offset = SidebarLiftGeometry.easedShift(element);
        element.style.translate = value;
        SidebarLiftGeometry.gaps.set(element, spring);
        spring.play(motion.dragSource, [offset], [room], ([y]) => ({ translate: `0px ${y}px` }), from?.velocity);
    }

    /** Makes room after the list reflows, picking up the gap's current velocity. */
    public static reflow(element: HTMLElement, top: number, room: number): void {
        const spring = SidebarLiftGeometry.gaps.get(element) ?? new SpringAnimation(element);
        const from = spring.sample();
        spring.cancel();
        element.style.translate = room ? `0px ${room}px` : "";
        const offset = top - element.getBoundingClientRect().top + room;
        SidebarLiftGeometry.gaps.set(element, spring);
        spring.play(motion.dragSource, [offset], [room], ([y]) => ({ translate: `0px ${y}px` }), from?.velocity);
    }

    /** The rows that belong directly to the drop list, through its accessible outline. */
    public static rowsOf(list: Element): HTMLElement[] {
        return [...list.querySelectorAll<HTMLElement>(SidebarLiftGeometry.listRows)].filter(
            (row) => row.offsetParent !== null,
        );
    }

    /** Resolves the innermost eligible target at the pointer's resting position. */
    public static aimUnder(
        x: number,
        y: number,
        item: LiftItem,
        targets: DropTargetList | null,
        shownTabId: string | null,
        scope: SidebarLiftScope,
    ): SidebarLiftAim | null {
        // Over the page area, the lift joins the shown cards as a split, at the
        // slot the pointer has passed, where the core offers it.
        const slot = SplitDropZone.insertionIndex(x, y, scope.practice);
        if (slot !== null) {
            const targetTabId = targets ? targets.split?.tabId : shownTabId;
            if (!targetTabId) return null;
            const split = SidebarSplitSlot({ targetTabId, index: slot });
            return new SidebarLiftAim(split, null, null, null, split, null);
        }
        // Only the lift's own sidebar takes it: the guide's practice sidebar and the window's are apart.
        // Rows moved aside to make room are read where they rest, so the room
        // never moves what the pointer aims at.
        const under = document
            .elementsFromPoint(x, y)
            .filter(
                (element) =>
                    (!scope.sidebar || scope.sidebar.contains(element)) &&
                    !SidebarElements.inOtherSpace(element) &&
                    !SidebarLiftGeometry.shiftOf(element),
            );
        const find = (selector: string): HTMLElement | null =>
            under.map((element) => element.closest<HTMLElement>(selector)).find((element) => element) ?? null;
        const restingAt = (selector: string): HTMLElement | null =>
            [...(scope.sidebar ?? document).querySelectorAll<HTMLElement>(selector)].find((element) => {
                if (element.offsetParent === null || SidebarElements.inOtherSpace(element)) return false;
                const bounds = SidebarLiftGeometry.resting(element);
                return x >= bounds.left && x <= bounds.right && y >= bounds.top && y <= bounds.bottom;
            }) ?? null;
        const middle = (element: HTMLElement): boolean => {
            const bounds = SidebarLiftGeometry.resting(element);
            return y >= bounds.top + bounds.height / 4 && y <= bounds.bottom - bounds.height / 4;
        };
        // What the lift carries is no place to drop it.
        const carriesFolder = (id: string): boolean =>
            item.carried ? item.carried.folderIds.includes(id) : item.kind.opensList && item.id === id;
        const carriesTab = (id: string): boolean =>
            item.carried ? item.carried.tabIds.includes(id) : !item.kind.opensList && item.id === id;

        const space = find("[data-space]");
        const spaceId = space?.dataset.space;
        if (spaceId && (!targets || targets.spaceIds.includes(spaceId)))
            return new SidebarLiftAim(SidebarSpaceTile({ spaceId }), null, null, null, null, spaceId);

        const folder = restingAt("[data-folder]");
        const folderId = folder?.dataset.folder;
        const folderSection = TabPlacement.named(folder?.dataset.location);
        if (
            folder &&
            folderId &&
            folderSection &&
            folder.matches('[data-collapsed="true"]') &&
            middle(folder) &&
            !carriesFolder(folderId)
        ) {
            const destination = SidebarListGap({ section: folderSection, folderId, beforeRowId: null });
            return new SidebarLiftAim(destination, null, folderId, null, null, null);
        }

        const tab = restingAt("[data-around-tab]");
        const tabId = tab?.dataset.aroundTab;
        if (
            tab &&
            tabId &&
            middle(tab) &&
            (!targets || targets.folderAroundTabIds.includes(tabId)) &&
            !carriesTab(tabId)
        )
            return new SidebarLiftAim(SidebarTabCentre({ tabId }), null, null, tabId, null, null);

        let list = find("[data-list-section]");
        if (!list) {
            // A pointer that strays past a list's top or bottom still reaches it.
            const lists = [...(scope.sidebar ?? document).querySelectorAll<HTMLElement>("[data-list-section]")].filter(
                (element) => !SidebarElements.inOtherSpace(element),
            );
            let nearest: { element: HTMLElement; distance: number } | null = null;
            for (const candidate of lists) {
                const bounds = candidate.getBoundingClientRect();
                if (x < bounds.left - 24 || x > bounds.right + 24) continue;
                const distance = y < bounds.top ? bounds.top - y : y > bounds.bottom ? y - bounds.bottom : 0;
                if (distance <= SidebarLiftGeometry.overshoot && (!nearest || distance < nearest.distance))
                    nearest = { element: candidate, distance };
            }
            list = nearest?.element ?? null;
        }
        if (!list) return null;
        const section = TabPlacement.named(list.dataset.listSection);
        const listFolderId = list.dataset.listFolder || null;
        if (!section) return null;
        if (targets && !targets.lists.some((target) => target.section === section && target.folderId === listFolderId))
            return null;

        const rows = SidebarLiftGeometry.rowsOf(list);
        const grid = list.classList.contains("pinned-grid");
        const before =
            rows.find((row) => {
                const bounds = SidebarLiftGeometry.resting(row);
                if (!grid) return y < bounds.top + bounds.height / 2;
                // The grid reads by lines: an earlier line, or this line left of the tile's middle.
                return y < bounds.top || (y <= bounds.bottom && x < bounds.left + bounds.width / 2);
            }) ?? null;
        const gap = SidebarListGap({ section, folderId: listFolderId, beforeRowId: before?.dataset.row ?? null });
        return new SidebarLiftAim(gap, gap, null, null, null, null);
    }

    // #endregion
}
