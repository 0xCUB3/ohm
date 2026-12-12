import { flushSync, tick, untrack } from "svelte";

import {
    type DropTargetList,
    messageOfRejection,
    PlaceSidebarLift,
    type PreparedSidebarLift,
    PrepareSidebarLift,
    type Rejection,
    type SelectedTabs,
    type SidebarOutline,
    type SidebarRowKind,
    type SpaceState,
    TabPlacement,
    ToastNotice,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { Timed } from "../../animation/Timed";
import { Portal } from "../../Portal";
import type { Session } from "../../Session";
import { SpaceAccess } from "../../spaces/SpaceAccess";
import { WindowNotices } from "../../WindowNotices";
import { PointerHold } from "../PointerHold";
import { SplitDropZone } from "../SplitDropZone";
import { SidebarElements } from "./SidebarElements";
import { SidebarLanding } from "./SidebarLanding";
import type { SidebarLiftAim } from "./SidebarLiftAim";
import { SidebarLiftCopies } from "./SidebarLiftCopies";
import { SidebarLiftGeometry, type SidebarLiftScope } from "./SidebarLiftGeometry";
import type { WindowSidebar } from "./WindowSidebar.svelte";
import { WindowTabDrop } from "./WindowTabDrop";

// #region Types

/** The pressed row and, for a selected row, the ordered roots it carries. */
export interface LiftItem {
    readonly kind: SidebarRowKind;
    readonly id: string;
    readonly carried?: { readonly tabIds: readonly string[]; readonly folderIds: readonly string[] };
}

/** What a lifted selection did where it landed. */
export interface Landing {
    readonly leftSpace: boolean;
    readonly selected: SelectedTabs;
    readonly copies: ReadonlyMap<string, string>;
}

/** How the sidebar's input updates its selection when a lift prepares or lands. */
export interface LiftSelection {
    /** Releases the pinned picks the core left behind. */
    releasePins(tabIds: readonly string[], remaining: SelectedTabs): void;
    /** Carries the selection to its new rows if its revision still matches. */
    landed(landing: Landing): void;
}

/** The lifted row, pointer and provisional destination drawn by the sidebar. */
export interface Lift {
    readonly item: LiftItem;
    readonly width: number;
    readonly height: number;
    readonly grab: { readonly x: number; readonly y: number };
    readonly room: number;
    readonly pointer: { readonly x: number; readonly y: number };
    readonly aim: SidebarLiftAim | null;
    readonly refusal: string | null;
}

type RowPositions = ReturnType<typeof SidebarLiftGeometry.layoutOf>;

interface LiftSource {
    readonly placement: TabPlacement;
    readonly folderId: string | null;
    readonly splitId: string | null;
    readonly positionModifiedAt: number | null;
}

interface LiftPress {
    readonly spaceId: string;
    readonly profileId: string;
    readonly item: LiftItem;
    readonly source: LiftSource;
    readonly outline: SidebarOutline;
    readonly shownTabId: string | null;
}

interface CommittedLanding {
    readonly picture: SidebarLanding | null;
    readonly zone: DOMRect | null;
    readonly rowId: string;
    readonly rowIds: ReadonlySet<string>;
}

// #endregion

/** A sidebar's lift, from one prepared selection to one typed drop. */
export class SidebarLift {
    // #region Static Variables

    /** Pointer travel that turns a press into a lift. */
    private static readonly distance = 4;

    /** Maximum time to leave the released lift on screen waiting for the core. */
    private static readonly dropWait = 1200;

    /** Suppresses the click synthesized after a lift ends. */
    private static readonly activationQuiet = 250;
    /** The band at each edge of the list that autoscrolls. */
    private static readonly scrollBand = 56;
    /** Scroll speed at the outer edge of the band, in pixels per frame. */
    private static readonly scrollStep = 14;

    // #endregion

    // #region Variables

    /** The window whose core prepares and places lifts. */
    private readonly session: Session;
    /** The sidebar projection used to validate the source and aim. */
    private readonly sidebar: WindowSidebar;
    /** The selection that follows the prepared and placed lift. */
    private readonly selection: LiftSelection;
    /** The latest pointer position and its resolved drop target. */
    private current: Lift | null;
    /** The core’s prepared selection and targets. */
    private plan: PreparedSidebarLift | null;
    /** The identity of the current press, invalidated when it ends. */
    private gesture: number;
    /** Whether the pointer has released and its aim is frozen. */
    private released: boolean;
    /** Whether this gesture sent its placement to the core. */
    private placing: boolean;
    /** Releases the active press’s listeners, capture and timers. */
    private cleanup: (() => void) | null;
    /** The source and sidebar outline when the press began. */
    private pressScope: LiftPress | null;
    /** The last sidebar outline used to reconcile the pointer. */
    private observedOutline: SidebarOutline | undefined;
    /** The last shown tab used to reconcile the pointer. */
    private observedTabId: string | null;
    /** The DOM that belongs to this press’s sidebar and window. */
    private scope: SidebarLiftScope;
    /** Rows temporarily moved aside for the provisional drop. */
    private roomy: HTMLElement[];
    private beforePlacement: RowPositions | null = null;
    private previewLayer: HTMLElement | null = null;
    private landing: SidebarLanding | null = null;
    private landingRows: ReadonlySet<string> | null = null;
    /** The time until which the release must not activate the row. */
    private quietUntil: number;

    /** The lift as the sidebar and page row draw it. */
    public lift: Lift | null;

    /** The measured pin slot, retained until the lift hands off to the placed tile. */
    public pinSize = $state.raw<Pick<DOMRectReadOnly, "width" | "height"> | null>(null);

    /** The placeholder is read from the visible lift and can never survive it. */
    private readonly splitIndex = $derived.by(() => {
        const lift = this.lift;
        return lift?.refusal ? null : (lift?.aim?.split?.index ?? null);
    });

    private readonly roomProjection = $derived.by(() => {
        const lift = this.lift;
        const gap = lift?.aim?.gap;
        if (!lift || lift.refusal || !gap || gap.section.isGrid) return null;
        return `${gap.section.name}/${gap.folderId ?? ""}/${gap.beforeRowId ?? ""}/${lift.room}`;
    });

    /** Whether releasing a drag should suppress activation of the pressed row. */
    public get suppressesActivation(): boolean {
        return performance.now() < this.quietUntil;
    }

    /** The mounted Space page whose rows this lift can move. */
    private get shownPage(): Element | null {
        const { sidebar } = this.scope;
        return sidebar?.querySelector(".space-page:not([aria-hidden])") ?? sidebar;
    }

    // #endregion

    // #region Constructors

    /** Binds the lift to one mounted sidebar and its selection. */
    public constructor(session: Session, sidebar: WindowSidebar, selection: LiftSelection) {
        this.session = session;
        this.sidebar = sidebar;
        this.selection = selection;
        this.current = null;
        this.plan = null;
        this.gesture = 0;
        this.released = false;
        this.placing = false;
        this.cleanup = null;
        this.pressScope = null;
        this.observedOutline = undefined;
        this.observedTabId = null;
        this.scope = { sidebar: null, practice: null };
        this.roomy = [];
        this.quietUntil = 0;
        this.lift = $state.raw<Lift | null>(null);

        $effect(() => {
            void this.roomProjection;
            const next = untrack(() => this.lift);
            if (next) untrack(() => this.makeRoom(next));
        });
        $effect(() => {
            void session.coreVersion;
            const outline = sidebar.space?.sidebar;
            const shownTabId = sidebar.shownTabId;
            untrack(() => this.reconcile(outline, shownTabId));
        });
        $effect(() => {
            const detach = SplitDropZone.shared.attach(session.windowId, () => this.splitIndex);
            return () => {
                detach();
                this.landing?.clear();
                this.finish(this.gesture, false);
            };
        });
    }

    // #endregion

    // #region Actions - Pressing

    /** Prepares the pressed row's capture and reports whether it took the press. */
    public press(item: LiftItem, event: PointerEvent & { currentTarget: HTMLElement }): boolean {
        const space = this.sidebar.space;
        if (event.button !== 0 || !event.isPrimary || !space) return false;
        if (this.pressScope) this.finish(this.gesture, false);
        const source = this.sourceOf(space, item);
        if (!source) return false;
        if (this.roomy.length) this.makeRoom(null);
        this.landing?.clear();
        this.landing = null;
        this.pinSize = null;
        const spaceId = space.id;
        const { currentTarget: element, pointerId } = event;
        const start = { x: event.clientX, y: event.clientY };
        const own = ++this.gesture;
        this.pressScope = {
            spaceId,
            profileId: space.profileId,
            item,
            source,
            outline: space.sidebar,
            shownTabId: this.sidebar.shownTabId,
        };
        this.scope = {
            sidebar: element.closest<HTMLElement>(".sidebar"),
            practice: element.closest<HTMLElement>("[data-practice-window]"),
        };
        // The source leaves layout during a lift; the sidebar keeps the pointer.
        const capture = this.scope.sidebar ?? document.documentElement;
        let letGo: (() => void) | null = null;
        let releaseSidebar: (() => void) | null = null;
        let scrolling = 0;
        let deadline: ReturnType<typeof setTimeout> | undefined;

        const scroll = (): void => {
            scrolling = 0;
            const now = this.current;
            const list = [...(this.scope.sidebar?.querySelectorAll<HTMLElement>(".tab-list") ?? [])].find(
                (candidate) => !SidebarElements.inOtherSpace(candidate),
            );
            if (!now || !list || this.released) return;
            const bounds = list.getBoundingClientRect();
            const top = SidebarLift.scrollBand - (now.pointer.y - bounds.top);
            const bottom = SidebarLift.scrollBand - (bounds.bottom - now.pointer.y);
            const depth = Math.max(top, bottom) / SidebarLift.scrollBand;
            const inside =
                now.pointer.x >= bounds.left &&
                now.pointer.x <= bounds.right &&
                now.pointer.y >= bounds.top &&
                now.pointer.y <= bounds.bottom;
            if (depth > 0 && inside) {
                const previous = list.scrollTop;
                list.scrollTop += (top > bottom ? -1 : 1) * SidebarLift.scrollStep * Math.min(depth, 1);
                if (list.scrollTop === previous) return;
                this.aimAt(now.pointer.x, now.pointer.y);
                scrolling = requestAnimationFrame(scroll);
            }
        };
        const cancel = (): void => this.finish(own, true);
        const move = (moved: PointerEvent): void => {
            if (moved.pointerId !== pointerId || this.released) return;
            if (!(moved.buttons & 1)) {
                cancel();
                return;
            }
            try {
                drag(moved);
            } catch (error: unknown) {
                cancel();
                throw error;
            }
        };
        const drag = (moved: PointerEvent): void => {
            const { clientX: x, clientY: y } = moved;
            if (this.current) {
                this.aimAt(x, y);
                if (!scrolling) scrolling = requestAnimationFrame(scroll);
                return;
            }
            if (Math.hypot(x - start.x, y - start.y) < SidebarLift.distance) return;
            if (!this.sourceIsPresent()) {
                cancel();
                return;
            }

            const before = SidebarLiftGeometry.drawnOf(this.shownPage);
            const bounds = element.getBoundingClientRect();
            letGo = PointerHold.shared.take();
            capture.setPointerCapture(pointerId);
            this.update({
                item,
                width: bounds.width,
                height: bounds.height,
                grab: {
                    x: Math.max(0, Math.min(1, (start.x - bounds.left) / bounds.width)),
                    y: Math.max(0, Math.min(1, (start.y - bounds.top) / bounds.height)),
                },
                room: SidebarLiftGeometry.roomFor(item, this.shownPage, bounds.height, this.session.appearance),
                pointer: { x, y },
                aim: null,
                refusal: null,
            });
            this.applyPlan();
            this.aimAt(x, y);
            void tick().then(() => {
                if (this.gesture === own) this.makeRoom(this.current, before);
            });
            scrolling = requestAnimationFrame(scroll);
        };
        const release = (released: PointerEvent): void => {
            if (released.pointerId !== pointerId || this.released) return;
            const now = this.current;
            const { clientX: x, clientY: y } = released;
            if (!now) {
                cancel();
                return;
            }
            if (x < 0 || x >= innerWidth || y < 0 || y >= innerHeight) {
                const press = this.pressScope;
                const canDrop = press && this.sourceIsPresent();
                cancel();
                if (canDrop)
                    void new WindowTabDrop(this.session).place(press.item, press.spaceId, press.profileId, {
                        x,
                        y,
                        anchorX: start.x,
                        anchorY: start.y,
                    });
                return;
            }
            try {
                if (now.pointer.x !== x || now.pointer.y !== y) this.aimAt(x, y);
                if (!this.current?.aim) {
                    cancel();
                    return;
                }
                this.released = true;
                this.quietUntil = performance.now() + SidebarLift.activationQuiet;
                cancelAnimationFrame(scrolling);
                releaseSidebar = PointerHold.sidebarDrop.take();
                letGo?.();
                letGo = null;
                deadline = setTimeout(cancel, SidebarLift.dropWait);
                if (this.plan) void this.drop(own);
            } catch (error: unknown) {
                cancel();
                throw error;
            }
        };
        const pointerCancel = (cancelled: PointerEvent): void => {
            if (cancelled.pointerId === pointerId && !this.released) cancel();
        };
        const lostCapture = (lost: PointerEvent): void => {
            // A mouse with the primary button down still reports to the window.
            // A release, pointer cancel or window blur ends that gesture.
            if (!(lost.buttons & 1)) pointerCancel(lost);
        };
        const key = (pressed: KeyboardEvent): void => {
            if (pressed.keyCode !== 0x1b) return;
            if (this.current) pressed.preventDefault();
            cancel();
        };
        const visibility = (): void => {
            if (document.hidden) cancel();
        };
        const shell = this.session.shell;
        const stopFrame = shell?.subscribeFrame(() => {
            if (!shell.frame.active) cancel();
        });
        this.cleanup = () => {
            clearTimeout(deadline);
            stopFrame?.();
            releaseSidebar?.();
            letGo?.();
            cancelAnimationFrame(scrolling);
            window.removeEventListener("pointermove", move);
            window.removeEventListener("pointerup", release);
            window.removeEventListener("pointercancel", pointerCancel);
            capture.removeEventListener("lostpointercapture", lostCapture);
            if (capture.hasPointerCapture(pointerId)) capture.releasePointerCapture(pointerId);
            window.removeEventListener("blur", cancel);
            document.removeEventListener("visibilitychange", visibility);
            window.removeEventListener("keydown", key, true);
            window.removeEventListener("contextmenu", cancel, true);
        };
        window.addEventListener("pointermove", move);
        window.addEventListener("pointerup", release);
        window.addEventListener("pointercancel", pointerCancel);
        capture.addEventListener("lostpointercapture", lostCapture);
        window.addEventListener("blur", cancel);
        document.addEventListener("visibilitychange", visibility);
        window.addEventListener("keydown", key, true);
        window.addEventListener("contextmenu", cancel, true);
        void this.prepare(own, spaceId, item);
        return true;
    }

    /** Asks the core for the typed selection and where it can go. */
    private async prepare(own: number, spaceId: string, item: LiftItem): Promise<void> {
        const { core, workspaceId, windowId } = this.session;
        try {
            this.planFor(
                own,
                await core.query(
                    PrepareSidebarLift({
                        workspaceId,
                        windowId,
                        spaceId,
                        pressedRowId: item.id,
                        tabIds: item.carried?.tabIds ?? (item.kind.opensList ? [] : [item.id]),
                        folderIds: item.carried?.folderIds ?? (item.kind.opensList ? [item.id] : []),
                    }),
                ),
            );
        } catch (error) {
            const show = this.gesture === own && this.current !== null;
            this.finish(own, true);
            if (!(error instanceof CoreRejection)) throw error;
            if (show) this.tell(error.rejection);
        }
    }

    /** Accepts preparation only while the requesting gesture still owns the lift. */
    private planFor(own: number, plan: PreparedSidebarLift): void {
        if (this.gesture !== own) return;
        this.plan = plan;
        const now = this.current;
        if (!now) return;
        this.applyPlan();
        // Release freezes the typed anchor, even if a subsequent turn changed the list under it.
        if (this.released) {
            void this.drop(own);
            return;
        }
        this.aimAt(now.pointer.x, now.pointer.y);
    }

    /** Leaves behind picks that the core excludes from the prepared selection. */
    private applyPlan(): void {
        const { plan, current } = this;
        if (!plan || !current || !plan.releasedPinIds.length) return;
        this.selection.releasePins(plan.releasedPinIds, plan.picks);
        const carried = current.item.carried;
        if (!carried) return;
        this.update({
            ...current,
            item: {
                ...current.item,
                carried: {
                    tabIds: carried.tabIds.filter((id) => !plan.releasedPinIds.includes(id)),
                    folderIds: carried.folderIds,
                },
            },
        });
    }

    /** Checks that the core still holds the source in the same position. */
    private sourceIsPresent(): boolean {
        const { pressScope } = this;
        const { space } = this.sidebar;
        if (
            !pressScope ||
            !space ||
            space.id !== pressScope.spaceId ||
            SpaceAccess.shared.isLocked(this.session.core, space)
        )
            return false;
        const before = pressScope.source;
        const now = this.sourceOf(space, pressScope.item);
        return (
            !!now &&
            now.placement === before.placement &&
            now.folderId === before.folderId &&
            now.splitId === before.splitId &&
            now.positionModifiedAt === before.positionModifiedAt
        );
    }

    /** Reads the source location and the tab’s organization revision. */
    private sourceOf(space: SpaceState, item: LiftItem): LiftSource | null {
        if (item.kind.opensList) {
            const folder = space.folders.find((row) => row.id === item.id);
            return folder
                ? { placement: folder.location, folderId: folder.parentId, splitId: null, positionModifiedAt: null }
                : null;
        }
        const tab = space.tabs.find((row) => row.id === item.id);
        return tab
            ? {
                  placement: tab.placement,
                  folderId: tab.folderId,
                  splitId: tab.splitGroupId,
                  positionModifiedAt: tab.positionModifiedAt?.getTime() ?? null,
              }
            : null;
    }

    /** Ends a moved or closed source and refreshes the aim when its surroundings change. */
    private reconcile(outline: SidebarOutline | undefined, shownTabId: string | null): void {
        const changed = outline !== this.observedOutline || shownTabId !== this.observedTabId;
        this.observedOutline = outline;
        this.observedTabId = shownTabId;
        if (!this.pressScope || this.placing) return;
        if (!this.sourceIsPresent()) {
            this.finish(this.gesture, true);
            return;
        }
        const now = this.current;
        if (changed && now && !this.released) this.aimAt(now.pointer.x, now.pointer.y);
    }

    /** Returns the prepared targets while their outline and shown tab still match. */
    private currentTargets(): DropTargetList | null {
        const press = this.pressScope;
        return press && press.outline === this.sidebar.space?.sidebar && press.shownTabId === this.sidebar.shownTabId
            ? (this.plan?.targets ?? null)
            : null;
    }

    // #endregion

    // #region Actions - Dropping

    /** Finds the typed destination at the pointer’s current coordinates. */
    private aimAt(x: number, y: number): void {
        const now = this.current;
        if (!now) return;
        const targets = this.currentTargets();
        const aim = SidebarLiftGeometry.aimUnder(x, y, now.item, targets, this.sidebar.shownTabId, this.scope);
        const refusal = this.plan?.targets.refusal ?? (aim?.split ? targets?.split?.refusal : null);
        this.update({ ...now, pointer: { x, y }, aim, refusal: refusal ? this.message(refusal) : null });
    }

    /** Places the frozen aim, always finishing this gesture when the attempt settles. */
    private async drop(own: number): Promise<void> {
        if (this.gesture !== own) return;
        const { current, plan, pressScope } = this;
        let landing: CommittedLanding | undefined;
        let stopFollowing: (() => void) | undefined;
        try {
            if (!current || !plan || !pressScope) return;
            const { aim } = current;
            const refusal = plan.targets.refusal ?? (aim?.split ? this.currentTargets()?.split?.refusal : null);
            if (refusal) this.tell(refusal);
            if (!aim || refusal || !this.sourceIsPresent()) return;

            this.placing = true;
            const picture = aim.split ? null : this.captureLanding();
            const zone = SidebarLiftGeometry.joinFrame(aim, this.scope);
            const { core, workspaceId, windowId } = this.session;
            // A batch updates the read model before Svelte moves the rows in the DOM.
            stopFollowing = core.state.subscribe((_changes, updated) => {
                if (this.gesture === own && updated) this.beforePlacement = SidebarLiftGeometry.drawnOf(this.shownPage);
            });
            const changes = await core.send(
                PlaceSidebarLift({
                    workspaceId,
                    windowId,
                    spaceId: pressScope.spaceId,
                    selection: plan.picks.selection,
                    destination: aim.destination,
                }),
            );
            stopFollowing();
            if (this.gesture !== own) return;
            const copies = new SidebarLiftCopies(workspaceId).collect(changes);
            if (current.item.carried) {
                this.selection.landed({ leftSpace: aim.spaceId !== null, selected: plan.picks, copies });
            }
            const createdFolder = aim.tabId
                ? this.sidebar.space?.tabs.find((tab) => tab.id === aim.tabId)?.folderId
                : undefined;
            const rowId = createdFolder ?? copies.get(current.item.id) ?? current.item.id;
            const rowIds = new Set([rowId]);
            if (!createdFolder && !zone && current.item.carried) {
                for (const tabId of current.item.carried.tabIds) rowIds.add(copies.get(tabId) ?? tabId);
                for (const folderId of current.item.carried.folderIds) rowIds.add(folderId);
            }
            landing = { picture, zone, rowId, rowIds };
        } catch (error: unknown) {
            if (!(error instanceof CoreRejection)) throw error;
            if (this.gesture === own) this.tell(error.rejection);
        } finally {
            stopFollowing?.();
            this.finish(own, !landing, landing);
        }
    }

    /** Reads the core’s notice for a refused lift. */
    private message(rejection: Rejection): string {
        return messageOfRejection(rejection) ?? ToastNotice.unavailable.text;
    }

    /** Posts the refusal once through the window’s notices. */
    private tell(rejection: Rejection): void {
        WindowNotices.shared.postFailure(this.message(rejection));
    }

    /** Publishes the lift on the sidebar and its owned drop zone. */
    private update(next: Lift | null): void {
        this.current = next;
        this.lift = next;
    }

    /** Puts the preview above the drawer, which translates and clips its own content. */
    public attachPreview(element: HTMLElement): () => void {
        this.previewLayer = element;
        const { sidebar } = this.scope;
        const host = sidebar?.closest(".browser-window") ?? null;
        if (sidebar && host) {
            const radius = getComputedStyle(sidebar).getPropertyValue("--sidebar-layer-radius");
            element.style.setProperty("--sidebar-layer-radius", radius);
        }
        const detach = Portal.to(() => host)(element);
        return () => {
            detach?.();
            if (this.previewLayer === element) this.previewLayer = null;
        };
    }

    /** The lift uses the grid's actual provisional tile, including balanced or stretched rows. */
    public measurePinGap(element: HTMLElement): () => void {
        const measure = (): void => {
            const { width, height } = element.getBoundingClientRect();
            if (width && height) this.pinSize = { width, height };
        };
        measure();
        const observer = new ResizeObserver(measure);
        observer.observe(element);
        return () => observer.disconnect();
    }

    /** Rows handed to the floating preview should bypass the ordinary collection motion. */
    public landsRow(rowId: string): boolean {
        return this.landingRows?.has(rowId) ?? false;
    }

    private captureLanding(): SidebarLanding | null {
        const preview = this.previewLayer?.querySelector<HTMLElement>(".lift-preview");
        const { sidebar } = this.scope;
        const host = sidebar?.closest<HTMLElement>(".browser-window") ?? sidebar;
        return preview && host ? new SidebarLanding(preview, host) : null;
    }

    /** Ends only the gesture that owns the lift, before any later reply or press can touch it. */
    private finish(own: number, returns: boolean, committed?: CommittedLanding): void {
        if (this.gesture !== own || !this.pressScope) return;
        const lift = this.current;
        const page = this.shownPage;
        const before = lift ? (!returns && this.beforePlacement) || SidebarLiftGeometry.drawnOf(page) : null;
        const picture =
            committed?.picture ?? (returns && lift && !Timed.reducesMotion() ? this.captureLanding() : null);
        const bounds = picture?.drawn();
        if (committed?.picture && !committed.zone) this.landingRows = committed.rowIds;
        this.beforePlacement = null;
        if (this.current) this.quietUntil = performance.now() + SidebarLift.activationQuiet;
        const finished = ++this.gesture;
        const cleanup = this.cleanup;
        this.cleanup = null;
        this.released = false;
        this.placing = false;
        this.plan = null;
        this.pressScope = null;
        try {
            cleanup?.();
        } finally {
            this.update(null);
            if (!before) this.makeRoom(null);
        }
        if (!before) return;
        const place = (): void => {
            if (this.gesture !== finished) return;
            this.makeRoom(null, before);
            if (picture && bounds && lift) this.land(picture, bounds, lift, committed);
        };
        if (committed) {
            // Lay out and cover the destination in the same turn that releases the lift.
            // Neither the old projection nor an uncovered destination is painted in between.
            try {
                flushSync();
                place();
            } finally {
                this.landingRows = null;
            }
            return;
        }
        void tick().then(place);
    }

    /** The preview takes the slot's frame, then gives the real row back to the pointer. */
    private land(picture: SidebarLanding, bounds: DOMRect, lift: Lift, committed?: CommittedLanding): void {
        const page = this.shownPage;
        const target = SidebarLiftGeometry.landedRow(page, committed?.rowId ?? lift.item.id);
        const zone = committed?.zone;
        const destination = zone ?? target?.getBoundingClientRect();
        if (!destination) return;
        const rows: HTMLElement[] = [];
        if (!zone) {
            for (const id of committed?.rowIds ?? [lift.item.id]) {
                const row = SidebarLiftGeometry.landedRow(page, id);
                if (!row) continue;
                rows.push(row.matches("[data-folder]") ? (row.closest<HTMLElement>(".folder-section") ?? row) : row);
            }
        }
        this.landing?.clear();
        this.landing = picture;
        picture.fly(
            bounds,
            destination,
            zone ? { x: lift.pointer.x - bounds.x, y: lift.pointer.y - bounds.y } : null,
            rows,
        );
    }

    // #endregion

    // #region Actions - Room

    /** Moves rows aside at the aim and resets all rows when the lift ends. */
    private makeRoom(next: Lift | null, before?: RowPositions): void {
        const page = this.shownPage;
        const room = new Map<HTMLElement, number>();
        const gap = next?.aim?.gap;
        if (next && gap && !next.refusal && page) {
            const list = [...page.querySelectorAll<HTMLElement>("[data-list-section]")].find(
                (element) =>
                    TabPlacement.named(element.dataset.listSection) === gap.section &&
                    (element.dataset.listFolder || null) === gap.folderId,
            );
            if (list && !gap.section.isGrid) {
                const rows = SidebarLiftGeometry.rowsOf(list);
                const anchor = rows.find((row) => row.dataset.row === gap.beforeRowId);
                const last = rows.at(-1);
                const top = anchor
                    ? SidebarLiftGeometry.resting(anchor).top
                    : last
                      ? SidebarLiftGeometry.resting(last).bottom + 1
                      : list.getBoundingClientRect().top;
                for (const element of SidebarLiftGeometry.layoutOf(page).keys()) {
                    if (SidebarLiftGeometry.resting(element).top >= top - 0.5) room.set(element, next.room);
                }
            }
        }
        const affected = new Set([...this.roomy, ...room.keys(), ...(before?.keys() ?? [])]);
        for (const element of affected) {
            if (!element.isConnected || element.offsetParent === null) continue;
            const rowId = element.dataset.motionTab ?? element.dataset.row;
            if (!next && rowId && this.landsRow(rowId)) {
                SidebarLiftGeometry.shift(element, 0);
                continue;
            }
            const top = before?.get(element)?.top;
            const slot = room.get(element) ?? 0;
            if (top === undefined) SidebarLiftGeometry.shift(element, slot);
            else SidebarLiftGeometry.reflow(element, top, slot);
        }
        this.roomy = [...room.keys()];
    }

    // #endregion
}
