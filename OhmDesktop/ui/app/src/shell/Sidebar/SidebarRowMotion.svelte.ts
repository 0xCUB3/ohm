import { untrack } from "svelte";

import { motion, type Spring } from "@ohm/design";

import { SpringAnimation } from "../../animation/SpringAnimation";
import { Timed } from "../../animation/Timed";
import type { Session } from "../../Session";
import { SidebarLayout } from "../SidebarLayout";
import type { SidebarLift } from "./SidebarLift.svelte";
import type { WindowSidebar } from "./WindowSidebar.svelte";

// #region Types

type RowKey = string | HTMLElement;

interface RowFrame {
    readonly element: HTMLElement;
    readonly bounds: DOMRect;
    readonly pose: readonly number[];
    readonly velocity: readonly number[];
}

interface RestingRow {
    readonly element: HTMLElement;
    readonly bounds: DOMRect;
    readonly split: HTMLElement | null;
    readonly scrolled: boolean;
    readonly slideDistance: number;
}

interface LeavingRow {
    readonly element: HTMLElement;
    readonly spring: SpringAnimation;
}

// #endregion

/** A collection transaction for BrowserSidebarListRows and PinnedTabGrid. */
export class SidebarRowMotion {
    // #region Static Variables

    private static readonly rows = ".sidebar-row, .pinned-tile, .split-card, .current-tabs-divider";
    private static readonly standing = [0, 0, 1, 1, 1];

    // #endregion

    // #region Variables

    private readonly sidebar: WindowSidebar;
    private readonly lift: SidebarLift;
    private readonly springs = new Map<HTMLElement, SpringAnimation>();
    private readonly leaving = new Map<RowKey, LeavingRow>();
    private page: Element | null = null;
    private spaceId: string | undefined;
    private readonly resting = new Map<RowKey, RestingRow>();
    private pageOrigin: DOMRect | null = null;
    private scrollTop = 0;
    private disclosed = false;
    private previousPinProjection: string | undefined;
    private pinProjectionChanged = false;

    private readonly pinProjection = $derived.by(() => {
        const lift = this.lift.lift;
        const gap = lift?.aim?.gap;
        return !lift?.refusal && gap?.section.isGrid ? (gap.beforeRowId ?? "") : undefined;
    });

    // #endregion

    // #region Constructors

    /** Measures the window's sidebar as its published rows move. */
    public constructor(session: Session, sidebar: WindowSidebar, lift: SidebarLift) {
        this.sidebar = sidebar;
        this.lift = lift;
        $effect(() => {
            void session.coreVersion;
            void sidebar.projection;
            void sidebar.element;
            const spaceId = sidebar.space?.id;
            const pinProjection = this.pinProjection;
            const reduces = Timed.reducesMotion();
            untrack(() => this.update(spaceId, pinProjection, reduces));
        });
        $effect(() => () => this.reset());
    }

    // #endregion

    // #region Actions - Layout

    /** Describes the row's indent in its folder or split as a style attribute. */
    public static placement(depth: number, inSplit: boolean): string {
        return Object.entries(SidebarLayout.rowPlacement(depth, inSplit))
            .map(([name, value]) => `${name}: ${value}`)
            .join("; ");
    }

    /** Describes the surface of a folder at `depth` as a style attribute. */
    public static sectionPlacement(depth: number): string {
        return Object.entries(SidebarLayout.sectionPlacement(depth))
            .map(([name, value]) => `${name}: ${value}`)
            .join("; ");
    }

    /** The next collection change is a disclosure, as in BrowserFolderHeaderControl. */
    public prepare(): void {
        this.disclosed = true;
    }

    private getPage(): Element | null {
        const aside = this.sidebar.element;
        return aside?.querySelector(".space-page:not([aria-hidden])") ?? null;
    }

    private rowsIn(page: Element): Map<RowKey, HTMLElement> {
        const rows = new Map<RowKey, HTMLElement>();
        for (const element of page.querySelectorAll<HTMLElement>(SidebarRowMotion.rows)) {
            if (element.offsetParent === null || element.closest("[data-departing-row]")) continue;
            rows.set(element.dataset.motionTab ?? element.dataset.row ?? element, element);
        }
        return rows;
    }

    private frame(element: HTMLElement, spring = this.springs.get(element)): RowFrame {
        const current = spring?.sample();
        return {
            element,
            bounds: element.getBoundingClientRect(),
            pose: current?.pose ?? SidebarRowMotion.standing,
            velocity: current?.velocity ?? [],
        };
    }

    private update(spaceId: string | undefined, pinProjection: string | undefined, reduces: boolean): void {
        const page = this.getPage();
        if (reduces || spaceId !== this.spaceId || page !== this.page) this.reset();
        this.page = page;
        this.spaceId = spaceId;
        this.pinProjectionChanged = pinProjection !== this.previousPinProjection;
        this.previousPinProjection = pinProjection;
        const timing = this.pinProjectionChanged
            ? motion.dragSource
            : this.disclosed
              ? motion.disclosure
              : motion.collection;
        this.disclosed = false;
        if (!page) return;

        const origin = page.getBoundingClientRect();
        const scrollTop = page.querySelector(".tab-list")?.scrollTop ?? 0;
        const after = this.rowsIn(page);
        const frames = new Map(Array.from(after.values(), (element) => [element, this.frame(element)]));
        if (!reduces && (!this.lift.lift || this.pinProjectionChanged) && this.resting.size) {
            this.settle(after, frames, page, timing, origin, scrollTop);
        }
        this.resting.clear();
        for (const [key, element] of after) {
            const { bounds, pose } = this.frame(element);
            const parent = element.parentElement?.closest<HTMLElement>(".split-card") ?? null;
            const outerPose = parent && this.springs.get(parent)?.sample()?.pose;
            this.resting.set(key, {
                element,
                split: parent,
                bounds: new DOMRect(
                    bounds.x - pose[0] - (outerPose?.[0] ?? 0),
                    bounds.y - pose[1] - (outerPose?.[1] ?? 0),
                    bounds.width / pose[2],
                    bounds.height / pose[3],
                ),
                scrolled: !!element.closest(".tab-list"),
                slideDistance: this.slideDistance(element, bounds.height / pose[3]),
            });
        }
        this.pageOrigin = origin;
        this.scrollTop = scrollTop;
        for (const [element, spring] of this.springs) {
            if (element.isConnected) continue;
            spring.cancel();
            this.springs.delete(element);
        }
    }

    private settle(
        after: Map<RowKey, HTMLElement>,
        frames: Map<HTMLElement, RowFrame>,
        page: Element,
        timing: Spring,
        origin: DOMRect,
        scrollTop: number,
    ): void {
        const before = new Map<RowKey, RowFrame>();
        for (const [key, row] of this.resting) {
            const { element, bounds, split, scrolled } = row;
            const current = this.springs.get(element)?.sample();
            const outer = split && this.springs.get(split)?.sample();
            const pose = current?.pose ?? SidebarRowMotion.standing;
            before.set(key, {
                element,
                pose,
                velocity: current?.velocity ?? [],
                bounds: new DOMRect(
                    bounds.x + origin.x - (this.pageOrigin?.x ?? origin.x) + pose[0] + (outer?.pose[0] ?? 0),
                    bounds.y +
                        origin.y -
                        (this.pageOrigin?.y ?? origin.y) +
                        pose[1] +
                        (outer?.pose[1] ?? 0) +
                        (scrolled ? this.scrollTop - scrollTop : 0),
                    bounds.width * pose[2],
                    bounds.height * pose[3],
                ),
            });
        }
        for (const [key, leaving] of this.leaving) {
            if (!before.has(key)) before.set(key, this.frame(leaving.element, leaving.spring));
        }
        for (const [key, element] of after) {
            const from = before.get(key);
            const to = frames.get(element);
            if (!to) continue;
            if (typeof key === "string" && this.lift.landsRow(key)) {
                this.springs.get(element)?.cancel();
                this.springs.delete(element);
                continue;
            }
            if (this.pinProjectionChanged && (!from || !element.classList.contains("pinned-tile"))) continue;
            if (from?.element === element && !this.moved(from, to)) continue;
            const leaving = this.leaving.get(key);
            if (leaving) this.remove(key, leaving);
            if (typeof key !== "string" && !from) continue;
            this.arrive(element, from, timing);
        }
        for (const [key, from] of before) {
            if (!this.pinProjectionChanged && typeof key === "string" && !after.has(key) && !this.leaving.has(key))
                this.depart(page, key, from, timing);
        }
    }

    private moved(from: RowFrame, to: RowFrame): boolean {
        return (
            Math.abs(from.bounds.left - from.pose[0] - (to.bounds.left - to.pose[0])) > 0.5 ||
            Math.abs(from.bounds.top - from.pose[1] - (to.bounds.top - to.pose[1])) > 0.5 ||
            Math.abs(from.bounds.width / from.pose[2] - to.bounds.width / to.pose[2]) > 0.5
        );
    }

    private arrive(element: HTMLElement, from: RowFrame | undefined, timing: Spring): void {
        const spring = this.springs.get(element) ?? new SpringAnimation(element);
        spring.cancel();
        const to = element.getBoundingClientRect();
        if (!to.width || !to.height) return;
        const morphs = from && (from.element !== element || element.classList.contains("pinned-tile"));
        // The split's card moves its members with it. The member starts relative to the card's new presentation.
        const pose = from
            ? [
                  from.bounds.left - to.left,
                  from.bounds.top - to.top,
                  morphs || from.pose[2] !== 1 ? from.bounds.width / to.width : 1,
                  morphs || from.pose[3] !== 1 ? from.bounds.height / to.height : 1,
                  from.pose[4],
              ]
            : [0, this.slideDistance(element, to.height), 1, 1, 0];
        this.springs.set(element, spring);
        spring.play(timing, pose, SidebarRowMotion.standing, SidebarRowMotion.keyframe, from?.velocity, () => {
            this.springs.delete(element);
        });
    }

    private depart(page: Element, key: string, from: RowFrame, timing: Spring): void {
        // A split card already carries its disappearing members.
        if (
            from.element.closest(".split-card") !== from.element &&
            from.element.closest(".split-card")?.isConnected === false
        )
            return;
        const element = from.element.cloneNode(true) as HTMLElement;
        element.inert = true;
        element.setAttribute("aria-hidden", "true");
        // The outgoing picture cannot participate in row lookup or own an outline branch.
        for (const node of [element, ...element.querySelectorAll("*")]) {
            node.removeAttribute("id");
            for (const name of node.getAttributeNames()) {
                if (name.startsWith("data-")) node.removeAttribute(name);
            }
        }
        element.setAttribute("data-departing-row", "");
        Object.assign(element.style, {
            position: "absolute",
            left: "0px",
            top: "0px",
            width: `${from.bounds.width}px`,
            height: `${from.bounds.height}px`,
            minHeight: "0",
            margin: "0",
            pointerEvents: "none",
        });
        page.append(element);
        const origin = element.getBoundingClientRect();
        element.style.left = `${from.bounds.left - origin.left}px`;
        element.style.top = `${from.bounds.top - origin.top}px`;
        const spring = new SpringAnimation(element);
        const leaving = { element, spring };
        this.leaving.set(key, leaving);
        spring.play(
            timing,
            [0, 0, 1, 1, from.pose[4]],
            [0, this.resting.get(key)?.slideDistance ?? 0, 1, 1, 0],
            SidebarRowMotion.keyframe,
            from.velocity,
            () => this.remove(key, leaving),
        );
    }

    private slideDistance(element: HTMLElement, height: number): number {
        return element.closest(".pinned-grid, .folder-section, .split-card > .sidebar-outline") ? 0 : -height;
    }

    private static keyframe([x, y, scaleX, scaleY, opacity]: readonly number[]): Keyframe {
        return { transform: `translate(${x}px, ${y}px) scale(${scaleX}, ${scaleY})`, opacity, transformOrigin: "0 0" };
    }

    private remove(key: RowKey, leaving: LeavingRow): void {
        leaving.spring.cancel();
        leaving.element.remove();
        this.leaving.delete(key);
    }

    private reset(): void {
        this.resting.clear();
        for (const spring of this.springs.values()) spring.cancel();
        this.springs.clear();
        for (const [key, leaving] of this.leaving) this.remove(key, leaving);
    }

    // #endregion
}
