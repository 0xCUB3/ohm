import { tick, untrack } from "svelte";

import {
    AppearanceNumber,
    PeekLabel,
    SettingsSection,
    SidebarChromeLabel,
    type SpaceState,
    type TabState,
    TextFormat,
    WindowChromeLabel,
} from "@ohm/contracts";
import { motion as tokens, type SpringCurve, SpringMotion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import { BrandColorStyle } from "../appearance/BrandColorStyle";
import type { Session } from "../Session";
import { ChromeLook } from "../spaces/ChromeLook.svelte";
import { SpacePager } from "../spaces/SpacePager";
import { CardSnapHold } from "./CardSnapHold";
import { PageFullscreen } from "./PageFullscreen";
import type { WindowSidebar } from "./Sidebar/WindowSidebar.svelte";
import { SidebarLayoutStore } from "./SidebarLayoutStore";
import { SidebarPresentation } from "./SidebarPresentation";
import { SidebarTreatments } from "./SidebarTreatments";
import { WindowFrameState } from "./WindowFrameState";
import { WindowMaterial } from "./WindowMaterial.svelte";

// #region Types

/** The window and Spaces whose chrome is drawn. */
interface ChromeLayoutSource {
    readonly session: Session;
    readonly space: SpaceState | undefined;
    readonly spaces: readonly SpaceState[];
}

interface PageGlide {
    readonly animation: Animation;
    readonly curve: SpringCurve;
}

// #endregion

/** The desktop window's page and sidebar geometry, as the Mac's BrowserWindowState keeps it. */
export class WindowChromeLayout {
    // #region Static Variables

    /** Formats the split card's accessibility label. */
    private static readonly text = TextFormat.shared;

    // #endregion

    // #region Variables

    /** The window and its Spaces. */
    private readonly source: ChromeLayoutSource;

    /** The width last saved to this device. */
    private committedWidth: number;

    /** Whether the sidebar was docked when its presentation was last saved. */
    private presentedBefore: boolean;

    private readonly pageGlides = new Map<HTMLElement, PageGlide>();

    /** The sidebar's morph between the dock, floating card and reveal edge. */
    public readonly sidebarMorph: WindowSidebar["morph"];

    /** The sidebar reveal edge's portal target, above the page area. */
    public edgeHost = $state<HTMLDivElement | null>(null);

    /** The element that takes the Space's chrome look. */
    public windowRoot = $state<HTMLDivElement | null>(null);

    /** The fullscreen page and its native disclosure. */
    public readonly fullscreen: PageFullscreen;

    /** The selected material and its native window backdrop. */
    public readonly material: WindowMaterial;

    private sidebarPlacement: SidebarPresentation;
    private hasSidebarReservation: boolean;
    private fullscreenSidebar = $state(SidebarPresentation.collapsed);

    /** The sidebar floats over the fullscreen page without changing its saved placement. */
    public get sidebar(): SidebarPresentation {
        return this.fullscreen.active ? this.fullscreenSidebar : this.sidebarPlacement;
    }

    /** Whether the ordinary sidebar is available, including its fullscreen hover edge. */
    public get showsSidebar(): boolean {
        return !this.fullscreen.active || this.appearance.revealsSidebarInFullScreen;
    }

    /** Whether the page leaves room for the sidebar during the current phase. */
    public get sidebarReserved(): boolean {
        return !this.fullscreen.active && this.hasSidebarReservation;
    }

    /** The current sidebar width in pixels, including while resizing. */
    public sidebarWidth: number;

    /** The current device appearance preferences. */
    public readonly appearance: Session["appearance"]["current"];

    /** The appearance choices that dress the window's tabs, folders and address field. */
    public readonly treatments: SidebarTreatments;

    /** Whether the shell frame has no rounded corners. */
    public readonly cornerless: boolean;

    /** The gap between the page, the window border and the sidebar. */
    public readonly pageSeam: number;

    /** The page card's corner follows the window's. */
    public readonly pageCorner: number;

    /** Whether the address bar sits on the page cards. */
    public readonly topAddress: boolean;

    /** The border and seam together, in pixels. */
    public get windowInset(): number {
        return this.appearance.windowBorderWidth + this.pageSeam;
    }

    /** The symbol on the leading card's sidebar toggle. */
    public get dockSymbol(): string {
        return this.appearance.sidebarOnRight ? "sidebar.right" : "sidebar.left";
    }

    /** The leading card's sidebar toggle label. */
    public get dockLabel(): string {
        return SidebarChromeLabel.dockSidebar.text;
    }

    /** The common address bar's accessibility label. */
    public get addressBarLabel(): string | undefined {
        return SettingsSection.addressBar.title ?? undefined;
    }

    /** The chosen accent, where the window's accent overrides its Space's color. */
    public get customAccent(): string | undefined {
        const accent = this.source.session.appearance.customAccent;
        return accent ? BrandColorStyle.css(accent) : undefined;
    }

    /** The selected-tab fill used with a device accent override. */
    public get customSelectedFill(): string | undefined {
        return this.source.session.appearance.customAccent
            ? "color-mix(in srgb, var(--chrome-accent) 18%, var(--surface-selected))"
            : undefined;
    }

    // #endregion

    // #region Constructors

    /** Follows the pager's look and restores the sidebar placement saved on this device. */
    public constructor(opened: Session, source: ChromeLayoutSource, windowSidebar: WindowSidebar) {
        this.source = source;
        this.material = new WindowMaterial(opened, source);
        this.fullscreen = new PageFullscreen(source.session.shell);
        this.appearance = $derived(this.source.session.appearance.current);
        this.treatments = new SidebarTreatments(opened.appearance);
        this.cornerless = $derived(WindowFrameState.isCornerless(this.source.session.shell));
        this.pageSeam = $derived(
            (this.appearance.windowBorderWidth * 1.5) / AppearanceNumber.windowBorderWidth.standard,
        );
        // BrowserChromeAppearance uses Ohm's radius when the host has no window-corner measurement.
        this.pageCorner = $derived(this.appearance.isBorderless ? 0 : 13);
        this.topAddress = $derived(this.appearance.addressBarPlacement.showsBarInPageCards);
        this.sidebarMorph = windowSidebar.morph;
        const layout = this;
        new ChromeLook(
            SpacePager.shared,
            {
                get element() {
                    return layout.windowRoot;
                },
                get spaces() {
                    return (source.session.coreVersion, source.spaces);
                },
            },
            opened.paints,
        );
        const restored = untrack(() => ({
            presented: SidebarLayoutStore.shared.initialIsPresented(source.session.windowId),
            width: SidebarLayoutStore.shared.initialWidth(source.session.windowId),
        }));
        this.sidebarPlacement = $state(restored.presented ? SidebarPresentation.docked : SidebarPresentation.collapsed);
        this.hasSidebarReservation = $state(restored.presented);
        this.sidebarWidth = $state(restored.width);
        this.committedWidth = restored.width;
        this.presentedBefore = restored.presented;
        $effect(() => {
            const presented = this.sidebarPlacement.isDocked;
            untrack(() => this.commitSidebarPresentation(presented));
        });
        $effect(() => {
            if (!this.fullscreen.active) this.fullscreenSidebar = SidebarPresentation.collapsed;
        });
        $effect.pre(() => {
            const topAddress = this.topAddress;
            const root = this.windowRoot;
            if (root) untrack(() => this.slidePageForBarChange(root, topAddress));
        });
        $effect(() => () => {
            for (const { animation } of this.pageGlides.values()) animation.cancel();
            this.pageGlides.clear();
        });
    }

    // #endregion

    // #region Actions - Window chrome

    /** Applies the Space's foreground tone and current frame and sidebar placement. */
    public windowClass(space: SpaceState): string {
        const { shell, paints } = this.source.session;
        return `browser-window main-chrome ${shell ? "with-title-bar" : ""} ${paints.toneOf(space).readsLight ? "reads-light" : "reads-dark"} sidebar-${this.sidebar.name}${this.cornerless ? " cornerless" : ""}`;
    }

    /** Takes the device's chosen accent, or the Space's own when no override is set. */
    public chromeAccent(space: SpaceState): string {
        return this.customAccent ?? BrandColorStyle.css(space.settings.paint.primary);
    }

    /** Shows the dock toggle only on the leading card while the sidebar is away from its dock. */
    public showsDockButton(leading: boolean): boolean {
        return leading && !this.sidebar.isDocked;
    }

    /** Speaks the name of the split card whose address bar this is. */
    public splitAddressLabel(tab: TabState | undefined): string {
        return WindowChromeLayout.text.format(WindowChromeLabel.splitPageBar.text, [
            tab?.displayTitle ?? PeekLabel.unnamedSource.text,
        ]);
    }

    private slidePageForBarChange(root: HTMLElement, topAddress: boolean): void {
        // BrowserRootDetailSurface lays the page out once, then makes up the difference with a layer offset.
        const pages = [...root.querySelectorAll<HTMLElement>(".space-content-page > .page-columns")];
        if (!pages.length) return;
        const start = pages.map((page) => page.getBoundingClientRect().top);
        const release = CardSnapHold.shared.take();
        void tick().then(() => {
            release();
            if (this.topAddress !== topAddress || !root.isConnected) return;
            pages.forEach((page, index) => {
                const previous = this.pageGlides.get(page);
                const elapsed = Number(previous?.animation.currentTime ?? 0);
                const velocity =
                    previous && elapsed < previous.curve.duration ? previous.curve.velocity(elapsed / 1000) : 0;
                previous?.animation.cancel();
                if (!page.isConnected || Timed.reducesMotion()) return;
                const top = page.getBoundingClientRect().top;
                const offset = (start[index] ?? top) - top;
                if (Math.abs(offset) < 0.5 && !velocity) return;
                const curve = SpringMotion.travel(tokens.chrome, -offset, velocity);
                const frames = Array.from({ length: 41 }, (_, sample) => {
                    const y = sample === 40 ? 0 : offset + curve.position((sample * curve.duration) / 40000);
                    return { translate: `0px ${y}px` };
                });
                const animation = page.animate(frames, { duration: curve.duration });
                const glide = { animation, curve };
                this.pageGlides.set(page, glide);
                const forget = (): void => {
                    if (this.pageGlides.get(page) === glide) this.pageGlides.delete(page);
                };
                void animation.finished.then(forget, forget);
            });
        });
    }

    // #endregion

    // #region Actions - Sidebar placement

    /** Floats a docked sidebar, or docks a floating one. */
    public toggleDock(): void {
        this.sidebarMorph.current?.toggle();
    }

    /** Gives the sidebar the placement reached by its animation. */
    public showSidebar(next: SidebarPresentation): void {
        if (this.fullscreen.active) {
            this.fullscreenSidebar = next.isDocked ? SidebarPresentation.floating : next;
            return;
        }
        this.sidebarPlacement = next;
    }

    /** Gives the page its final viewport at the sidebar's handoff. */
    public reserveSidebar(reserves: boolean): void {
        if (!this.fullscreen.active) this.hasSidebarReservation = reserves;
    }

    /** Updates the width while the resize handle moves. */
    public resizeSidebar(width: number): void {
        this.sidebarWidth = width;
    }

    /** Saves the width once the person releases the resize handle. */
    public commitSidebarWidth(width: number): void {
        if (width === this.committedWidth) return;
        this.committedWidth = width;
        SidebarLayoutStore.shared.capture(this.source.session.windowId, { width });
    }

    /** Keeps the docked state on this device once it changes. */
    private commitSidebarPresentation(presented: boolean): void {
        if (presented === this.presentedBefore) return;
        this.presentedBefore = presented;
        SidebarLayoutStore.shared.capture(this.source.session.windowId, { isPresented: presented });
    }

    // #endregion
}
