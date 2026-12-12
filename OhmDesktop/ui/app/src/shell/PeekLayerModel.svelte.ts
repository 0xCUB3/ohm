import { untrack } from "svelte";

import {
    NativeView,
    PagePhase,
    type PageState,
    PeekDestinationMenu,
    PeekLabel,
    SettingsItem,
    type SpaceState,
    SpaceWell,
    TextFormat,
} from "@ohm/contracts";
import { motion } from "@ohm/design";

import { Timed } from "../animation/Timed";
import { BrandColorStyle } from "../appearance/BrandColorStyle";
import { SpecialKey } from "../core/SpecialKey";
import type { Session } from "../Session";
import { LinkPreferencesModel } from "../settings/LinkPreferencesModel.svelte";
import { PageStills } from "../spaces/PageStills";
import type { CoreMenuPresenter } from "./ContextMenu/CoreMenuPresenter";
import { PageFullscreen } from "./PageFullscreen";
import { PeekMotion } from "./PeekMotion";
import { PageAddressLoads } from "./Sidebar/PageAddressLoads.svelte";
import type { LinkHoverSnapshot, WindowLinkHover } from "./WindowLinkHover.svelte";
import type { Peek, PeekExit } from "./WindowPeek.svelte";

// #region Types

/** The page surface store shared with normal page cards. */
export interface PeekSurfaces {
    pageContentId(session: Session, pageId: string): Promise<string | null>;
}

/** The window’s current Peek and the actions its owner handles. */
export interface PeekLayerProps {
    readonly session: Session;
    readonly menus: CoreMenuPresenter;
    readonly linkHover: WindowLinkHover;
    readonly peek: Peek;
    readonly spaces: readonly SpaceState[];
    readonly hidden: boolean;
    readonly guestCommitted: boolean;
    readonly painted: boolean;
    onClose(): void;
    onEscape(): void;
    onOpenIn(spaceId: string): void;
    readonly exit?: PeekExit;
}

// #endregion

/** Presents a document over its source page, as the Mac's BrowserPeekOverlay. */
export class PeekLayerModel {
    // #region Static Variables

    private static readonly text = TextFormat.shared;
    private static readonly stillWait = 1000;

    // #endregion

    // #region Variables

    private readonly layer: PeekLayerProps;
    private readonly surfaces: PeekSurfaces;
    private readonly links: LinkPreferencesModel;
    private readonly loads = PageAddressLoads.withinWindow();
    private readonly pageId: string;
    private readonly page: PageState | undefined;
    private readonly framed: string | null | undefined;
    private readonly tint: SpaceState["settings"]["paint"]["wells"][number] | null;
    private readonly live: boolean;
    public readonly canReveal: boolean;
    private loadedFrame: HTMLIFrameElement | undefined;
    private framesElapsed: boolean;
    private paintWaitEnded: boolean;
    private receiveStill: ((url: string) => void) | undefined;
    private stillBeforeCapture: string | null = null;
    private requestStill = $state.raw<(() => void) | undefined>();
    private capturedForReturn = false;

    /** The spring that animates the stack and scrim. */
    public readonly motion: PeekMotion;

    /** The hosted surface, once it has been created. */
    public content: string | null;

    /** The document element, bound by the layer as it is mounted. */
    public element: HTMLEmbedElement | HTMLIFrameElement | undefined;
    public stack = $state<HTMLElement>();
    public card = $state<HTMLElement>();
    public still = $state<string>();
    public handedOff = $state(false);
    public atRest = $state(false);

    /** Whether Peek's document is filling its window. */
    public get isFullscreen(): boolean {
        return PageFullscreen.includes(this.layer.session.shell, this.pageId);
    }

    /** The picture of the embedded page that can travel back without resizing it. */
    public get returnStill(): string | undefined {
        void PageStills.shared.version;
        return PageStills.shared.still(this.pageId)?.url;
    }

    /** The Space the link came from. */
    public readonly space: SpaceState | null;

    /** Whether the page runs in a native surface with its own first-paint report. */
    public readonly guest: boolean;

    /** The fallback iframe's committed address when it can be drawn. */
    public readonly frame: string | null | undefined;

    /** The size the person selected in Links settings. */
    public readonly share: number;

    /** The scrim's override when the page underneath should stay bright. */
    public get scrimBackground(): string | undefined {
        return this.links.current?.dimsPageBehindPeek === false ? "transparent" : undefined;
    }

    /** The tint and tone from the source Space's background well. */
    public readonly readsLight: boolean;

    /** The bar's CSS tint, when the Space has one. */
    public readonly barTint: string | undefined;

    public get isPulling(): boolean {
        return this.layer.peek.pull?.dragging ?? false;
    }

    public get isPromoting(): boolean {
        return this.layer.exit?.isPromoting ?? false;
    }

    /** The tab's own loading surface takes over if the guest could not supply a still. */
    public get unpicturedHandoff(): boolean {
        return this.handedOff && !this.still;
    }

    /** What assistive technologies call the dialog. */
    public get sourceLabel(): string {
        this.layer.session.coreVersion;
        const sourceId = this.layer.peek.sourcePageId;
        const source = sourceId ? this.layer.session.core.state.pages.get(sourceId) : null;
        const title = sourceId
            ? source?.live.title || source?.live.url || PeekLabel.unnamedSource.text
            : NativeView.settings.title;
        return PeekLayerModel.text.format(PeekLabel.source.text, [title]);
    }

    /** The Space name the destination controls announce. */
    public get destination(): string {
        return this.space?.settings.name ?? SettingsItem.externalLinkSpace.title;
    }

    /** The help for the button that keeps the Peek in its own Space. */
    public get destinationHelp(): string {
        return PeekLayerModel.text.format(PeekLabel.openInSpace.text, [this.destination]);
    }

    /** The visible link hover preview for the Peek's page, if any. */
    public get linkHover(): LinkHoverSnapshot | null {
        return this.layer.hidden ? null : this.layer.linkHover.stateFor(this.pageId);
    }

    // #endregion

    // #region Constructors

    /** Presents the window's active Peek and returns its actions to the owner. */
    public constructor(layer: PeekLayerProps, surfaces: PeekSurfaces) {
        this.layer = layer;
        this.surfaces = surfaces;
        this.space = $derived(this.layer.spaces.find((space) => space.id === this.layer.peek.spaceId) ?? null);
        this.guest = $derived(!!(this.layer.session.shell || this.layer.session.guests));
        this.framesElapsed = $state(false);
        this.paintWaitEnded = $state(false);
        this.pageId = $derived(this.layer.peek.pageId);
        this.page = $derived(this.layer.session.state.pages.get(this.pageId));
        this.framed = $derived(
            (this.layer.session.engineVersion, this.layer.session.engine?.pages.get(this.pageId)?.url),
        );
        this.tint = $derived(this.space?.settings.paint.wells[SpaceWell.background.slot] ?? null);
        this.live = $derived(this.page?.phase === PagePhase.live);
        this.canReveal = $derived(
            this.guest
                ? !!this.page?.live.failure ||
                      (this.framesElapsed &&
                          (this.layer.painted ||
                              this.paintWaitEnded ||
                              (!!this.page?.live.url && this.loads?.reveals(this.page) === true)))
                : !!this.page?.live.url,
        );
        this.loadedFrame = $state<HTMLIFrameElement>();
        this.content = $state<string | null>(null);
        this.element = $state<HTMLEmbedElement | HTMLIFrameElement>();
        this.frame = $derived(!this.layer.session.shell ? this.framed : undefined);
        this.share = $derived(this.layer.session.appearance.current.peekSize);
        this.readsLight = $derived(this.tint?.textTone.readsLight ?? false);
        this.barTint = $derived(this.tint ? BrandColorStyle.css(this.tint.picked.colors[0]) : undefined);
        this.links = new LinkPreferencesModel(this.layer);
        this.motion = new PeekMotion(
            layer.session.appearance,
            layer.peek,
            () => !!layer.exit?.returnsToSource(this.pageId),
            () => this.settle(),
        );
        $effect(() => {
            const pageId = this.pageId;
            const unmount = this.layer.exit?.mounted(pageId, this);
            return () => {
                unmount?.();
                this.layer.exit?.onComplete(pageId);
            };
        });
        $effect(() => this.findSurface());
        $effect(() => {
            if (this.stack) this.motion.followPull(this.stack);
        });
        $effect(() => {
            if (this.content && !this.layer.hidden)
                return this.layer.session.guests?.holdEscape(this.pageId, () => this.layer.onEscape());
        });
        $effect(() => {
            if (this.layer.hidden || this.isPulling) return;
            const focus = this.isPromoting ? this.stack : this.content ? this.element : undefined;
            focus?.focus({ preventScroll: true });
        });
        $effect(() => this.waitForPaint());
        $effect(() => this.reveal());
        $effect(() => this.captureForReturn());
        $effect(() => this.readStill());
        $effect(() => {
            const capture = this.requestStill;
            if (capture && this.element && this.canReveal) untrack(capture);
        });
    }

    // #endregion

    // #region Actions - Controls

    /** Closes the Peek from its button or scrim. */
    public close(): void {
        this.layer.onClose();
    }

    /** Escape closes a Peek when its own chrome has the keyboard. */
    public keyDown(event: KeyboardEvent): void {
        if (event.defaultPrevented || !SpecialKey.escape.matches(event)) return;
        event.preventDefault();
        event.stopPropagation();
        this.layer.onEscape();
    }

    /** Keeps the page in the source Space. */
    public openIn(): void {
        this.layer.onOpenIn(this.layer.peek.spaceId);
    }

    /** Opens the core's list of Space destinations below its button. */
    public chooseDestination(button: HTMLElement): void {
        this.layer.menus.openBelow(button, PeekDestinationMenu({ workspaceId: this.layer.session.workspaceId }));
    }

    /** Records that the fallback document loaded in its current frame. */
    public loaded(event: Event): void {
        if (event.currentTarget instanceof HTMLIFrameElement) this.loadedFrame = event.currentTarget;
    }

    // #endregion

    // #region Actions - Keeping a page

    private settle(): void {
        this.atRest = true;
    }

    private captureForReturn(): void {
        const card = this.card;
        if (!this.layer.session.shell || !card || !this.element || !this.canReveal || this.capturedForReturn) return;
        this.capturedForReturn = true;
        this.capture(card);
    }

    private capture(card: HTMLElement): void {
        const stills = PageStills.shared;
        const unshow = stills.showing(card, this.pageId);
        stills.leaving(this.layer.session.core);
        unshow();
    }

    /** Captures the already-drawing guest before the core changes which tab owns it. */
    public async preparePromotion(signal: AbortSignal): Promise<void> {
        const card = this.card;
        if (!this.layer.session.shell || !card || signal.aborted) return;
        const stills = PageStills.shared;
        const id = this.pageId;
        this.stillBeforeCapture = stills.still(id)?.url ?? null;
        const url = await new Promise<string | undefined>((resolve) => {
            const done = (picture?: string): void => {
                clearTimeout(timeout);
                signal.removeEventListener("abort", abort);
                this.requestStill = undefined;
                this.receiveStill = undefined;
                resolve(picture);
            };
            const abort = (): void => done();
            const timeout = setTimeout(abort, PeekLayerModel.stillWait);
            signal.addEventListener("abort", abort, { once: true });
            this.requestStill = () => {
                this.requestStill = undefined;
                this.receiveStill = done;
                this.capture(card);
            };
        });
        if (!signal.aborted) this.still = url;
    }

    private readStill(): void {
        const stills = PageStills.shared;
        void stills.version;
        const still = stills.still(this.pageId);
        if (still && this.stillBeforeCapture !== still.url) this.receiveStill?.(still.url);
    }

    /** Keeps the decoded page on screen while the normal embed takes over. */
    public flyToTab(tabId: string): Promise<void> | undefined {
        this.handedOff = true;
        const destination = this.destinationFrame(tabId);
        if (!destination) this.still = undefined;
        if (!this.still || !this.stack || !this.card || !destination) return;
        const row = document.querySelector<HTMLElement>(`.tab-row[data-motion-tab="${CSS.escape(tabId)}"]`);
        const animation = this.motion.promote(this.stack, this.card, destination.getBoundingClientRect(), row);
        if (!animation) return;
        return animation.finished.then(
            () => undefined,
            () => undefined,
        );
    }

    /** Waits for the new embed's frame and the flight before removing the still. */
    public async completePromotion(
        tabId: string,
        pageId: string,
        adopted: boolean,
        flight?: Promise<void>,
    ): Promise<void> {
        if (!this.still || !adopted) {
            await flight;
            return;
        }
        await new Promise<void>((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve())));
        const frame = this.destinationFrame(tabId);
        const drawn = frame?.matches("embed") ? PageStills.shared.drawn(this.layer.session.core, pageId) : undefined;
        await Promise.all([flight, drawn]);
    }

    public resetPromotion(): void {
        this.still = undefined;
    }

    private destinationFrame(tabId: string): HTMLElement | null {
        const column = `.space-content-page.live .page-column[data-tab-id="${CSS.escape(tabId)}"]`;
        return (
            document.querySelector<HTMLElement>(`${column} .page-frame:not([data-hidden])`) ??
            document.querySelector<HTMLElement>(`${column} .page-card`)
        );
    }

    // #endregion

    // #region Actions - Document

    private findSurface(): (() => void) | undefined {
        const pageId = this.pageId;
        if (!this.guest || !this.live || this.content) return;
        let current = true;
        void this.surfaces.pageContentId(this.layer.session, pageId).then((id) => {
            if (current && id) this.content = id;
        });
        return () => {
            current = false;
        };
    }

    private waitForPaint(): (() => void) | undefined {
        if (!this.layer.guestCommitted) return;
        const frames = setTimeout(() => {
            this.framesElapsed = true;
        }, 34);
        const limit = setTimeout(() => {
            this.paintWaitEnded = true;
        }, 1500);
        return () => {
            clearTimeout(frames);
            clearTimeout(limit);
        };
    }

    private reveal(): (() => void) | undefined {
        const embed = this.element;
        if (!(embed instanceof HTMLIFrameElement) || this.loadedFrame !== embed || !this.canReveal) return;
        const { duration, css: easing } = Timed.of(motion.contentReveal);
        const reveal = embed.animate([{ opacity: 0 }, { opacity: 1 }], {
            duration: Timed.reducesMotion() ? 0 : duration,
            delay: Timed.reducesMotion() ? 0 : 34,
            easing,
            fill: "both",
        });
        return () => reveal.cancel();
    }

    // #endregion
}
