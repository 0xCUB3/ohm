import { untrack } from "svelte";
import type { TransitionConfig } from "svelte/transition";

import {
    AppPreferencesStatics,
    DesignLayout,
    type NowPlayingWidgetCard,
    SidebarChromeLabel,
    type SidebarWidgetAction,
    type SidebarWidgetCard,
    type SidebarWidgetDeck,
    type SidebarWidgetMedia,
    SidebarWidgets,
    TextFormat,
} from "@ohm/contracts";
import { entranceScale, motion, spacing } from "@ohm/design";

import { Presence } from "../../animation/Presence";
import type { Session } from "../../Session";
import { TabIconImages } from "../../TabIconImages";
import { SoftwareUpdates } from "../../updates/SoftwareUpdates.svelte";
import { PageMediaSessions } from "../TabStatus/PageMediaSessions.svelte";
import { SidebarWidgetCommands } from "./SidebarWidgetCommands";

/** The application deck shown outside the Space pager, like BrowserSidebarWidgetHost. */
export class SidebarWidgetsModel {
    // #region Static Variables

    private static readonly visibleRearCards = 2;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly updates = SoftwareUpdates.shared;
    private readonly sessions = PageMediaSessions.shared;
    private deck = $state.raw<SidebarWidgetDeck | null>(null);
    private requested = $state<string | null>(null);
    private transportWidth = $state(Infinity);
    private wheelAt = -Infinity;
    private wheelTravel = 0;
    private wheelStepped = false;

    public readonly deckLabel = SidebarChromeLabel.sidebarWidgets.text;
    public readonly stepperLabel = SidebarChromeLabel.chooseSidebarWidget.text;
    public readonly selected = $derived(this.deck?.cards.find((card) => card.id === this.deck?.selectedId));
    public readonly cards = $derived(this.deck?.cards ?? []);
    public readonly undercards = $derived(this.rearCards());
    public readonly hasChoices = $derived(this.cards.length > 1);
    public readonly showsTransportCorners = $derived(
        this.transportWidth >= DesignLayout.sidebarPointerTarget * 2 + DesignLayout.sidebarWidgetPlayback.points,
    );

    private readonly artwork = $derived.by(() => {
        const media = this.selected?.media;
        const publication = media ? this.sessions.session(media.pageId) : null;
        return publication && publication.document === media?.document ? publication.artwork : null;
    });
    public artworkUrl = $state<string | null>(null);

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
        $effect(() => {
            const workspace = session.state.workspaces.get(session.workspaceId);
            const isPrivate = workspace?.kind.isPrivate ?? true;
            const media = isPrivate ? [] : this.media();
            const update = isPrivate ? null : this.updates.widget;
            const request = this.requested;
            const previous = untrack(() => this.deck);
            let current = true;
            void session.core
                .query(
                    SidebarWidgets({
                        platform: session.platform,
                        isPrivate,
                        preferences: workspace?.appPreferences ?? AppPreferencesStatics.default,
                        media,
                        update,
                        previousInsertions: previous?.insertions ?? [],
                        selectedId: previous?.selectedId ?? null,
                        requestedId: request,
                    }),
                )
                .then((deck) => {
                    if (!current) return;
                    this.deck = deck;
                    if (request) this.requested = null;
                })
                .catch(() => undefined);
            return () => {
                current = false;
            };
        });
        $effect(() => {
            const url = this.artwork
                ? URL.createObjectURL(new Blob([this.artwork as BlobPart], { type: "image/png" }))
                : null;
            this.artworkUrl = url;
            return () => {
                if (url) URL.revokeObjectURL(url);
            };
        });
    }

    // #endregion

    // #region Actions - Deck

    public static presence(node: Element): TransitionConfig {
        return Presence.transition(node, {
            pose: { y: node.clientHeight, opacity: 0 },
            timing: motion.spaceSwipe,
        });
    }

    public static cardTransition(node: Element): TransitionConfig {
        return Presence.transition(node, {
            pose: { opacity: 0, scale: entranceScale },
            timing: motion.spaceSwipe,
        });
    }

    public select(card: SidebarWidgetCard): void {
        this.requested = card.id;
    }

    public stepLabel(card: SidebarWidgetCard, index: number): string {
        return TextFormat.shared.format(SidebarChromeLabel.sidebarWidgetChoice.text, [
            index + 1,
            card.media?.title ?? card.update?.title ?? card.label,
        ]);
    }

    /** The Mac's transport falls back to the centered playback button when the skip controls cannot fit. */
    public transportButtons(media: NowPlayingWidgetCard): readonly SidebarWidgetAction[] {
        const corners = DesignLayout.sidebarPointerTarget * 2;
        const gaps = Math.max(0, media.transport.length - 1) * spacing.small;
        const buttons = media.transport.reduce(
            (width, action) =>
                width +
                (action.isProminent ? DesignLayout.sidebarWidgetPlayback.points : DesignLayout.sidebarPointerTarget),
            0,
        );
        return this.transportWidth >= corners + gaps + buttons
            ? media.transport
            : media.transport.filter((action) => action.isProminent);
    }

    /** Watches the row's available width without changing its layout during the resize. */
    public measureTransport(): (node: HTMLElement) => () => void {
        return (node) => {
            const observer = new ResizeObserver(([entry]) => {
                this.transportWidth = entry?.contentRect.width ?? Infinity;
            });
            observer.observe(node);
            return () => observer.disconnect();
        };
    }

    /** Gives the deck's wheel and drag ownership to the card rather than the Space pager. */
    public attachInput(): (node: HTMLElement) => () => void {
        return (node) => {
            const listeners = new AbortController();
            const { signal } = listeners;
            let start: PointerEvent | null = null;
            let flipped = false;
            node.addEventListener("wheel", (event) => this.wheel(event), { signal, passive: false });
            node.addEventListener(
                "pointerdown",
                (event) => {
                    if (event.button !== 0) return;
                    start = event;
                    flipped = false;
                },
                { signal },
            );
            node.addEventListener(
                "pointerup",
                (event) => {
                    if (!start || start.pointerId !== event.pointerId) return;
                    const x = event.clientX - start.clientX;
                    const y = event.clientY - start.clientY;
                    start = null;
                    const travel = Math.abs(x) > Math.abs(y) ? x : y;
                    flipped = this.hasChoices && Math.abs(travel) >= DesignLayout.sidebarWidgetDragThreshold.points;
                    if (flipped) this.step(travel < 0 ? 1 : -1);
                },
                { signal },
            );
            node.addEventListener(
                "pointercancel",
                () => {
                    start = null;
                },
                { signal },
            );
            node.addEventListener(
                "click",
                (event) => {
                    if (!flipped || event.detail === 0) return;
                    flipped = false;
                    event.preventDefault();
                    event.stopPropagation();
                },
                { signal, capture: true },
            );
            return () => listeners.abort();
        };
    }

    private wheel(event: WheelEvent): void {
        if (!this.hasChoices || event.ctrlKey) return;
        event.preventDefault();
        if (event.timeStamp - this.wheelAt > 120) {
            this.wheelTravel = 0;
            this.wheelStepped = false;
        }
        this.wheelAt = event.timeStamp;
        if (this.wheelStepped) return;
        this.wheelTravel += Math.abs(event.deltaX) >= Math.abs(event.deltaY) ? event.deltaX : event.deltaY;
        if (
            event.deltaMode === WheelEvent.DOM_DELTA_PIXEL &&
            Math.abs(this.wheelTravel) < DesignLayout.sidebarWidgetDragThreshold.points
        )
            return;
        this.wheelStepped = true;
        this.step(this.wheelTravel > 0 ? 1 : -1);
    }

    private step(offset: number): void {
        const { cards, selected } = this;
        const index = cards.findIndex((card) => card.id === selected?.id);
        const next = cards[(index + offset + cards.length) % cards.length];
        if (next) this.select(next);
    }

    private rearCards(): SidebarWidgetCard[] {
        const { cards, selected } = this;
        const index = cards.findIndex((card) => card.id === selected?.id);
        return [...cards.slice(index + 1), ...cards.slice(0, index)]
            .slice(0, SidebarWidgetsModel.visibleRearCards)
            .reverse();
    }

    public perform(card: SidebarWidgetCard, action: SidebarWidgetAction): void {
        if (this.selected?.id !== card.id) return;
        new SidebarWidgetCommands(this.session, card.media).perform(action);
    }

    private media(): SidebarWidgetMedia[] {
        const { state, workspaceId } = this.session;
        const sessions: SidebarWidgetMedia[] = [];
        for (const page of state.pages.values()) {
            if (page.workspaceId !== workspaceId || !page.tabId || !page.phase.holdsEnginePage) continue;
            const space = state.workspaces.get(workspaceId)?.spaces.get(page.spaceId);
            const tab = space?.tabs.find((entry) => entry.id === page.tabId);
            const media = this.sessions.session(page.id);
            if (tab && media) {
                sessions.push({
                    pageId: page.id,
                    document: media.document,
                    ordinal: media.ordinal,
                    ownerTitle: tab.displayTitle,
                    title: media.title,
                    artist: media.artist,
                    album: media.album,
                    playback: media.playback,
                    muted: media.muted,
                    actions: media.actions,
                    dismissed: media.dismissed,
                });
            }
        }
        return sessions;
    }

    public favicon(media: NowPlayingWidgetCard): string | null {
        const page = this.session.state.pages.get(media.pageId);
        return page?.tabId ? TabIconImages.cached(page.tabId) : null;
    }

    // #endregion
}
