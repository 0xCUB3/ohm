import { flushSync, type Snippet, untrack } from "svelte";
import type { Attachment } from "svelte/attachments";
import { MediaQuery } from "svelte/reactivity";

import type { SpaceState } from "@ohm/contracts";
import type { ShellTransport } from "@ohm/core-client";
import { motion as tokens } from "@ohm/design";

import { Timed } from "../animation/Timed";
import type { WindowAppearance } from "../appearance/WindowAppearance.svelte";
import { Portal } from "../Portal";
import type { SpacePaints } from "../spaces/SpacePaints.svelte";
import { CardSnapHold } from "./CardSnapHold";
import type { MenuLayer } from "./ContextMenu/MenuLayer.svelte";
import { PointerHold } from "./PointerHold";
import { PreviewState } from "./PreviewState.svelte";
import type { SidebarMotion } from "./Sidebar/WindowSidebar.svelte";
import { SidebarFlight, type SidebarPose } from "./SidebarFlight";
import { SidebarMorphStep } from "./SidebarMorphStep";
import { SidebarPresentation } from "./SidebarPresentation";

// #region Types

/** The sidebar's placement, inputs and content supplied by its window. */
export interface SidebarSlotProps {
    appearance: WindowAppearance;
    /** The paint each Space wears in this window, which its banner draws. */
    paints: SpacePaints;
    presentation: SidebarPresentation;
    onPresentation: (presentation: SidebarPresentation) => void;
    reservesPage: boolean;
    onReservation: (reserves: boolean) => void;
    /** Where the window reaches the sidebar's toggle. */
    morph: { current: SidebarMotion | null };
    /** The sidebar's width, which the docked column and the floating card share. */
    width: number;
    onResize: (width: number) => void;
    /** A resize settled on `width`, to keep for the window. */
    onResizeEnded: (width: number) => void;
    spaceId: string;
    /** The window's Spaces, whose banners the card blends between as the Space pager moves. */
    spaces: readonly SpaceState[];
    /** The window's shell, which says whether the window is the active one; none in a development browser. */
    shell: ShellTransport | null;
    /**
     * Where the window's leading edge takes the pointer: a layer after the page
     * area, since Chromium lays each box's drag area over those before it.
     */
    edgeHost: HTMLElement | null;
    /** The window's menus, whose open menu keeps a floating sidebar out. */
    menuLayer: MenuLayer;
    children?: Snippet;
}

/** Reactive input from the sidebar slot and its native frame reader. */
export interface SidebarSlotInput {
    readonly current: SidebarSlotProps;
    readonly nativeFullscreen: boolean | null;
}

interface Point {
    readonly x: number;
    readonly y: number;
}

interface SidebarMorph {
    readonly step: SidebarMorphStep;
    readonly flight: SidebarFlight;
}

// #endregion

/** Tracks the window edge, reveals its card and animates the sidebar, as BrowserRootModel does. */
export class SidebarSlotModel {
    // #region Static Variables

    private static readonly edgeSlack = 24;
    private static readonly still: SidebarPose = { x: 0, y: 0, dressing: 0, shadow: 0 };

    /** How far the floating card is inset from the window's edge. */
    public static readonly cardInset = 7;

    /** How far the pointer can move beside the card before it retreats. */
    public static readonly retreatMargin = 30;

    // #endregion

    // #region Variables

    private readonly input: SidebarSlotInput;

    private get props(): SidebarSlotProps {
        return this.input.current;
    }

    /** The sidebar element that moves between presentations. */
    public slot: HTMLDivElement | null = null;

    /** The resize handle that counts as part of the card. */
    public grip = $state<HTMLDivElement | null>(null);

    /** The shadow laid out beside the moving card. */
    public shadow: HTMLDivElement | null = null;

    /** The reveal strip mounted on the window edge. */
    public strip = $state<HTMLDivElement | null>(null);

    /** The highlight beneath the hit strip while its width is adjusted. */
    public revealPreview = $state<HTMLDivElement | null>(null);

    private reveal: ReturnType<typeof setTimeout> | undefined;

    private pointer: Point | null = null;

    private outside = false;

    private resting: Point | null = null;

    private running: SidebarMorph | null = null;

    private spaceHold = $state<ReturnType<typeof setTimeout> | undefined>(undefined);

    private previousRevealWidth: number;

    private readonly browserFullscreen = new MediaQuery("(display-mode: fullscreen)");

    private readonly hoverAllowed = $derived.by(
        () =>
            this.props.appearance.current.revealsSidebarInFullScreen ||
            !(this.input.nativeFullscreen ?? this.browserFullscreen.current),
    );

    private morphing = $state(false);

    /** Whether a presented sidebar can be resized. */
    public get showsResizeHandle(): boolean {
        return !this.props.presentation.isCollapsed && !this.morphing;
    }

    /** Whether the reveal strip can take the pointer. */
    public get showsRevealStrip(): boolean {
        return this.props.presentation.isCollapsed && this.hoverAllowed;
    }

    /** Whether the window is laying out the floating card and its margins. */
    public get isFloating(): boolean {
        return this.props.presentation.isFloating;
    }

    private get gestureHoldsSidebar(): boolean {
        return PointerHold.shared.isHeld || PointerHold.sidebarDrop.isHeld;
    }

    /** Whether moving off the float into a guest page can put the card away. */
    public get tracksRetreat(): boolean {
        return (
            this.isFloating &&
            !this.morphing &&
            this.spaceHold === undefined &&
            !this.gestureHoldsSidebar &&
            !PreviewState.shared.shown &&
            !this.props.menuLayer.isOpen
        );
    }

    /** The resize handle's center in the window. */
    public get resizeCenter(): string {
        return this.props.presentation.resizeCenter(this.props.width, SidebarSlotModel.cardInset);
    }

    /** The width over which the pointer holds the card. */
    public get cardRegionWidth(): number {
        return SidebarSlotModel.cardInset + this.props.width + SidebarSlotModel.retreatMargin;
    }

    /** The class list for the sidebar and its current motion. */
    public get slotClass(): string {
        return `sidebar-slot ${this.props.presentation.name}${this.morphing ? " morphing" : ""}`;
    }

    /** The card shadow's class list. */
    public get shadowClass(): string {
        return `sidebar-card-shadow ${this.props.presentation.name}`;
    }

    // #endregion

    // #region Constructors

    /** Hooks up the card and drawer to the mounted window. */
    public constructor(input: SidebarSlotInput) {
        this.input = input;
        this.previousRevealWidth = untrack(() => this.props.appearance.current.sidebarRevealWidth);
        $effect(() => () => {
            this.stop();
            clearTimeout(this.reveal);
            clearTimeout(this.spaceHold);
            if (this.props.presentation.isFloating && this.props.reservesPage) this.props.onReservation(false);
        });

        $effect(() => {
            if (!this.gestureHoldsSidebar && !PreviewState.shared.shown && !this.props.menuLayer.isOpen)
                untrack(() => this.retreat());
        });

        $effect(() => {
            const transport = this.props.shell;
            return untrack(() => {
                const moved = (event: MouseEvent): void => {
                    this.pointer = { x: event.clientX, y: event.clientY };
                    this.outside = false;
                    this.retreat();
                };
                const released = (event: PointerEvent): void => {
                    if (event.isPrimary && event.button === 0 && PointerHold.shared.isHeld) moved(event);
                };
                const leftWindow = (event: MouseEvent): void => {
                    const through = this.leftThroughLeadingEdge(
                        this.pointer,
                        { x: event.clientX, y: event.clientY },
                        this.props.appearance.current.sidebarOnRight,
                    );
                    this.pointer = null;
                    if (through && this.isActive()) {
                        this.outside = true;
                        if (this.props.presentation.isCollapsed) this.revealByPointer();
                        return;
                    }
                    clearTimeout(this.reveal);
                    this.reveal = undefined;
                    this.retreat();
                };
                const root = document.documentElement;
                const leftSlotFocus = (event: FocusEvent): void => {
                    if (event.target instanceof HTMLElement && this.slot?.contains(event.target))
                        queueMicrotask(() => this.retreat());
                };
                document.addEventListener("mousemove", moved, true);
                document.addEventListener("pointerup", released, true);
                document.addEventListener("focusout", leftSlotFocus, true);
                root.addEventListener("mouseleave", leftWindow);
                const lostFocus = (): void => {
                    if (this.isActive()) return;
                    this.outside = false;
                    this.retreat();
                };
                const stopFrame = transport?.subscribeFrame(lostFocus);
                if (!transport) window.addEventListener("blur", lostFocus);
                return () => {
                    if (!transport) window.removeEventListener("blur", lostFocus);
                    document.removeEventListener("mousemove", moved, true);
                    document.removeEventListener("pointerup", released, true);
                    document.removeEventListener("focusout", leftSlotFocus, true);
                    root.removeEventListener("mouseleave", leftWindow);
                    stopFrame?.();
                };
            });
        });

        $effect(() => {
            const now = this.props.presentation;
            untrack(() => {
                if (now.isCollapsed) this.resting = this.pointer;
            });
        });

        $effect(() => {
            const handle = this.props.morph;
            handle.current = this;
            return () => {
                handle.current = null;
            };
        });

        $effect(() => {
            const width = this.props.appearance.current.sidebarRevealWidth;
            const preview = this.revealPreview;
            const changed = width !== this.previousRevealWidth;
            this.previousRevealWidth = width;
            if (!changed || !preview) return;
            const { duration, delay, css } = Timed.of(tokens.sidebarRevealZonePreview);
            const reduced = untrack(() => Timed.reducesMotion());
            const animation = preview.animate([{ opacity: 1 }, { opacity: reduced ? 1 : 0 }], {
                delay: reduced ? 0 : delay,
                duration: reduced ? delay + duration : duration,
                easing: css,
                fill: "backwards",
            });
            return () => animation.cancel();
        });
    }

    // #endregion

    // #region Actions - Pointer

    private isActive(): boolean {
        return this.props.shell ? this.props.shell.frame.active : document.hasFocus();
    }

    private held(): boolean {
        const active = document.activeElement;
        return (
            this.gestureHoldsSidebar ||
            PreviewState.shared.shown !== null ||
            this.props.menuLayer.isOpen ||
            this.grip?.classList.contains("active") === true ||
            (active instanceof HTMLElement &&
                !!this.slot?.contains(active) &&
                (active instanceof HTMLInputElement || active.matches(":focus-visible")))
        );
    }

    private onCard(): boolean {
        if (!this.isFloating) return this.slot?.matches(":hover") === true || this.grip?.matches(":hover") === true;
        if (!this.pointer || !this.slot) return false;
        const { x, y } = this.pointer;
        const { top, bottom } = this.slot.getBoundingClientRect();
        const distance = this.props.appearance.current.sidebarOnRight ? innerWidth - x : x;
        if (distance >= 0 && distance <= this.cardRegionWidth && y >= top && y < bottom) return true;
        const panel = document.elementFromPoint(x, y)?.closest(".site-control-panel:not([inert])") ?? null;
        return this.slot.contains(panel);
    }

    private keepsCard(): boolean {
        return this.held() || (this.isActive() && (this.onCard() || this.outside));
    }

    /** Lets the card retreat unless the pointer or a menu holds it out. */
    public retreat(): void {
        if (this.morphing || this.spaceHold !== undefined || !this.props.presentation.isFloating || this.keepsCard())
            return;
        this.begin(SidebarMorphStep.retreat);
    }

    private revealByPointer(): void {
        clearTimeout(this.reveal);
        this.reveal = undefined;
        if (!this.hoverAllowed || !this.props.presentation.isCollapsed) return;
        this.begin(SidebarMorphStep.reveal);
    }

    /** Starts the hover delay for this movement on the reveal strip. */
    public reach(event: MouseEvent): void {
        const at = { x: event.clientX, y: event.clientY };
        if (this.resting) {
            if (this.resting.x === at.x && this.resting.y === at.y) return;
            this.resting = null;
        }
        if (!this.hoverAllowed || this.reveal !== undefined || !this.isActive()) return;
        const delay = this.props.appearance.current.sidebarRevealDelay;
        if (!delay) {
            this.revealByPointer();
            return;
        }
        this.reveal = setTimeout(() => {
            this.reveal = undefined;
            // A window put aside meanwhile keeps its sidebar away.
            if ((this.strip?.matches(":hover") || this.outside) && this.isActive()) this.revealByPointer();
        }, delay);
    }

    /** Lets the card retreat after the pointer leaves its surfaces. */
    public left(event: MouseEvent): void {
        // Out of the window, where it went decides.
        if (!this.props.presentation.isFloating || event.relatedTarget === null) return;
        setTimeout(() => {
            // The card's resize handle, riding its edge, counts as the card.
            if (!this.onCard()) this.retreat();
        }, 0);
    }

    private leftThroughLeadingEdge(from: Point | null, to: Point, right: boolean): boolean {
        const x = (point: Point): number => (right ? innerWidth - point.x : point.x);
        if (x(to) >= 0) return false;
        const start = from ?? to;
        const crossing = x(start) === x(to) ? to.y : start.y - (x(start) / (x(to) - x(start))) * (to.y - start.y);
        return crossing >= -SidebarSlotModel.edgeSlack && crossing <= innerHeight + SidebarSlotModel.edgeSlack;
    }

    /** Sends the window-edge surface to the native hit region's host. */
    public edgePortal(): Attachment {
        return Portal.to(() => this.props.edgeHost);
    }

    /** Cancels the reveal delay on a pointer leaving the strip within the window. */
    public leftStrip(event: MouseEvent): void {
        if (event.relatedTarget === null) return;
        clearTimeout(this.reveal);
        this.reveal = undefined;
    }

    /** Brings the card into view when the person clicks the reveal strip. */
    public revealNow(): void {
        if (!this.props.presentation.isCollapsed) return;
        clearTimeout(this.reveal);
        this.reveal = undefined;
        this.begin(SidebarMorphStep.reveal);
    }

    // #endregion

    // #region Actions - Morphing

    private stop(): void {
        const running = this.running;
        this.running = null;
        if (!running) return;
        running.flight.cancel();
    }

    private place(next: SidebarPresentation, reserves: boolean, morphing = false): void {
        const release = reserves !== this.props.reservesPage ? CardSnapHold.shared.take() : undefined;
        flushSync(() => {
            this.morphing = morphing;
            this.props.onPresentation(next);
            this.props.onReservation(reserves);
        });
        release?.();
    }

    private begin(step: SidebarMorphStep): void {
        const slot = this.slot;
        const factor = this.props.appearance.sidebarMotionFactor;
        const reserves = step.reservesPage ?? this.props.reservesPage;
        if (!slot || !factor || Timed.reducesMotion()) {
            this.stop();
            const next = step.docks ? SidebarPresentation.docked : step.presentation;
            this.place(next, next.isDocked);
            return;
        }

        const from = slot.getBoundingClientRect();
        const dressing = [
            ...slot.querySelectorAll<HTMLElement>(":scope > .sidebar-card-dressing, :scope > .sidebar-card-border"),
        ];
        const opacity = dressing[0] ? Number(getComputedStyle(dressing[0]).opacity) : 0;
        const shadow = this.shadow;
        const shadowOpacity = shadow ? Number(getComputedStyle(shadow).opacity) : 0;
        const velocity = this.running?.flight.velocity ?? SidebarSlotModel.still;
        this.stop();
        this.place(step.presentation, reserves, step.morphsDock);
        const to = slot.getBoundingClientRect();
        const flight = new SidebarFlight(
            slot,
            shadow,
            dressing,
            { ...step.spring, visualDuration: step.spring.visualDuration * factor },
            { x: from.left - to.left, y: from.top - to.top, dressing: opacity, shadow: shadowOpacity },
            { x: 0, y: 0, dressing: Number(!step.presentation.isDocked), shadow: Number(step.presentation.isFloating) },
            velocity,
            step.handoff ? step.handoff.visualDuration * factor * 1000 : null,
        );

        let handedOff = false;
        const advance = (): void => {
            if (this.running?.flight !== flight || handedOff) return;
            handedOff = true;
            if (step.next) {
                this.begin(step.next);
                return;
            }
            // Put the page back at full width once the card has left its seat.
            this.place(step.presentation, false);
            this.retreat();
        };
        this.running = { step, flight };
        void flight.handoff?.finished.then(advance, () => undefined);
        void flight.finished.then(
            () => {
                if (this.running?.flight !== flight) return;
                if (flight.handoff) advance();
                if (this.running?.flight !== flight) return;
                this.stop();
                this.morphing = false;
                this.retreat();
            },
            () => undefined,
        );
    }

    private hide(): void {
        if (Timed.reducesMotion() || !this.props.appearance.sidebarMotionFactor) {
            this.stop();
            this.place(this.keepsCard() ? SidebarPresentation.floating : SidebarPresentation.collapsed, false);
            return;
        }
        // A second toggle can turn back before the opening card reaches its seat.
        if (this.props.presentation.isFloating && !this.props.reservesPage) {
            this.begin(SidebarMorphStep.retreat);
            return;
        }
        this.begin(SidebarMorphStep.undock);
    }

    private dock(): void {
        if (this.props.reservesPage) {
            this.begin(SidebarMorphStep.attach);
            return;
        }
        this.begin(this.props.presentation.isCollapsed ? SidebarMorphStep.openToDock : SidebarMorphStep.approach);
    }

    /** Keeps a card under the pointer or returns the sidebar to the dock. */
    public toggle(): void {
        clearTimeout(this.reveal);
        clearTimeout(this.spaceHold);
        this.reveal = undefined;
        this.spaceHold = undefined;
        const docks = this.running?.step.docks ?? this.props.presentation.isDocked;
        if (docks) this.hide();
        else this.dock();
    }

    /** Lets the card show the new Space, renewing the Mac's hold on another shortcut. */
    public revealForSpaceShortcut(): void {
        if (!this.props.appearance.current.revealsSidebarOnSpaceShortcut || this.running?.step.docks) return;
        if (!this.props.presentation.isCollapsed && this.spaceHold === undefined) return;
        clearTimeout(this.reveal);
        this.reveal = undefined;
        clearTimeout(this.spaceHold);
        this.spaceHold = setTimeout(() => {
            this.spaceHold = undefined;
            this.retreat();
        }, tokens.spaceShortcutSidebarHold * 1000);
        if (this.props.presentation.isCollapsed) this.begin(SidebarMorphStep.reveal);
    }

    // #endregion
}
