import { untrack } from "svelte";

import {
    PagePhase,
    PagePresentation,
    type PageState,
    ShowStartPage,
    type SpaceState,
    TabPlacement,
    TabSurface,
} from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { RetentionSweep } from "../RetentionSweep";
import type { Session } from "../Session";
import { PageStills } from "../spaces/PageStills";
import { SpaceAccess } from "../spaces/SpaceAccess";
import { SpaceNavigation } from "../spaces/SpaceNavigation";
import { SpacePager } from "../spaces/SpacePager";
import type { SpaceQuestions } from "../spaces/SpaceQuestions.svelte";
import type { WindowProcessFailures } from "./PageFailure/WindowProcessFailures.svelte";
import { PagePresentationReading } from "./PagePresentationReading.svelte";
import { SpaceCards } from "./SpaceCards";
import type { WindowContents } from "./WindowContents.svelte";
import { WindowSplitColumns } from "./WindowSplitColumns";

// #region Types

/** The window's session as the component receives it. */
interface WindowSpaceSource {
    readonly session: Session;
}

// #endregion

/** Projects the core's window and what its Spaces show, including what to display on entry. */
export class WindowSpaceState {
    // #region Variables

    /** The window as supplied by its parent. */
    private readonly source: WindowSpaceSource;

    /** Local bookkeeping for entry into a Space. */
    private readonly contents: WindowContents;

    /** The session this window currently draws. */
    public get session(): Session {
        return this.source.session;
    }

    /** The core's presentation reading for the card the window shows. */
    private readonly presentation: PagePresentationReading;

    /** Whether the current card's own presentation is a Start Page. */
    public readonly showsStartPage: boolean;

    /** The core window this interface draws. */
    public readonly window = $derived(this.session.state.windows.get(this.session.windowId));

    /** The workspace the window stands in. */
    public readonly workspace = $derived(this.session.state.workspaces.get(this.session.workspaceId));

    /** The workspace’s Spaces in pager order. */
    public readonly spaces = $derived.by(() => this.contents.spaces);

    /** The Space the core shows in this window. */
    public readonly space = $derived.by(() => this.contents.space);

    /** The identity of the current Space. */
    private readonly shownSpaceId = $derived(this.space?.id ?? null);

    /** The current Space’s focused tab. */
    public readonly shownTabId = $derived.by(() => {
        const window = this.window;
        return window?.shownTabs.find((shown) => shown.spaceId === window.shownSpaceId)?.tabId ?? null;
    });

    /** The tab this window shows in each Space. */
    public readonly shownTabs = $derived(
        new Map(
            (this.window?.shownTabs ?? []).flatMap((shown) =>
                shown.tabId ? [[shown.spaceId, shown.tabId] as const] : [],
            ),
        ),
    );

    /** The order the pager follows, compared by value. */
    private readonly spaceIds = $derived(this.spaces.map((candidate) => candidate.id).join());

    /** The pages this workspace's cards can show, including failed creations. */
    public readonly pages = $derived.by(() => {
        const { workspaceId, windowId, state } = this.session;
        const pages = [...state.pages.values()].filter(
            (candidate) =>
                candidate.workspaceId === workspaceId &&
                (candidate.phase.holdsEnginePage || candidate.phase === PagePhase.failed),
        );
        return pages.sort((left, right) => Number(right.windowId === windowId) - Number(left.windowId === windowId));
    });

    /** The live page identity for each tab. */
    public readonly pagesByTab = $derived(
        new Map(
            [...this.pages]
                .reverse()
                .flatMap((candidate) =>
                    candidate.tabId && candidate.phase.holdsEnginePage
                        ? [[candidate.tabId, candidate.id] as const]
                        : [],
                ),
        ),
    );

    /** The current tab’s page. */
    public readonly page = $derived(this.pages.find((candidate) => candidate.tabId === this.shownTabId) ?? null);

    /** The tabs whose cards are asking for a live page. */
    public readonly opening = new Set<string>();

    /** The current Space’s focused tab state. */
    private readonly tab = $derived(this.space?.tabs.find((candidate) => candidate.id === this.shownTabId));

    /** The previous Space reached by the window. */
    private enteredSpace: string | null = null;

    /** The Space whose Start Page is opening on entry. */
    public readonly enteringSpace: { current: string | null } = { current: null };

    /** Split widths and interaction for this window. */
    public readonly splitColumns: WindowSplitColumns;

    /** The current Space’s card arrangement. */
    public readonly cards = $derived(SpaceCards.inSpace(this.window, this.space?.id ?? "", this.shownTabId));

    /** The tabs whose cards the window shows now. */
    public readonly shownCards = $derived(this.cards.tabIds);

    /** Whether the current Space must be unlocked before it shows its cards. */
    public readonly shownSpaceLocked = $derived(
        (this.session.coreVersion, !!this.space && SpaceAccess.shared.isLocked(this.session.core, this.space)),
    );
    /** Whether this is a private window. */
    public readonly isPrivate = $derived(this.workspace?.kind.isPrivate ?? false);

    /** The live pages already drawn in the focused Space, which passive cards leave to it. */
    public readonly livePageIds = $derived(
        new Set(
            this.cards.tabIds.flatMap((tabId) => {
                const shownPage = this.pagesByTab.get(tabId);
                return shownPage ? [shownPage] : [];
            }),
        ),
    );

    // #endregion

    // #region Constructors

    /** Reads the window, follows its Space pager, and continues pending Space work. */
    public constructor(
        source: WindowSpaceSource,
        opened: Session,
        contents: WindowContents,
        spaceQuestions: SpaceQuestions,
        processFailures: WindowProcessFailures,
    ) {
        this.source = source;
        this.contents = contents;
        // Links and documents other apps hand Ohm open where the core places
        // them, once the window shows the browser rather than first-run Setup;
        // the private window opens only what another window hands it.
        $effect(() => untrack(() => this.session.role.hearOpens(this.session)));

        // The Space pager follows the Space the window shows, and asks for the one a swipe settles on.
        const spaceNavigation = new SpaceNavigation(opened, SpacePager.shared, PageStills.shared);
        $effect(() => {
            const ids = this.spaceIds;
            const shownId = this.shownSpaceId;
            if (shownId === null) return;
            untrack(() => SpacePager.shared.update(ids.split(","), shownId, spaceNavigation));
        });
        // A Space whose deletion the last launch began goes now, as the Mac's window carries it on.
        $effect(() => untrack(() => spaceQuestions.resumeDeletions()));
        // Spaces that ask for authentication lock once Ohm is no longer in front, as the Mac's do.
        $effect(() => untrack(() => SpaceAccess.shared.lockWhenOhmInactive(this.session)));
        // Each Space's tab cleanup and data retention run while this window is in use, as the Mac's scenes sweep.
        $effect(() => untrack(() => new RetentionSweep(this.session).start()));
        // What the page card shows is the core's answer for the shown tab. A tab
        // whose surface is a page and that has none restores itself, as the Mac's
        // window restores the tab it shows.
        this.presentation = new PagePresentationReading(
            untrack(() => this.session.core),
            () => ({
                surface: this.tab?.surface ?? null,
                hasPage: this.page !== null,
                hasNavigationFailure: !!this.page?.live.failure,
                hasProcessFailure: this.page !== null && processFailures.has(this.page.id),
                restoresUnloaded: !this.window?.cards
                    .find((cards) => cards.spaceId === this.shownSpaceId)
                    ?.heldUnloadedTabIds.includes(this.tab?.id ?? ""),
            }),
        );

        this.showsStartPage = $derived(this.presentation.current === PagePresentation.startPage);

        // Only entering another Space asks for a Start Page.
        $effect(() => {
            const entered = this.shownSpaceId;
            untrack(() => this.enter(entered));
        });
        this.splitColumns = untrack(() => new WindowSplitColumns(this.session));
    }

    // #endregion

    // #region Actions - Space entry

    /** Shows a Start Page on entry instead of opening a remembered unloaded web tab. */
    private enter(entered: string | null): void {
        const { space, session } = this;
        const previous = this.enteredSpace;
        this.enteredSpace = entered;
        if (!space || previous === null || previous === space.id) return;
        if (this.tab?.surface !== TabSurface.webPage || this.page) return;
        const spaceId = space.id;
        this.enteringSpace.current = spaceId;
        void session.core
            .send(
                ShowStartPage({
                    workspaceId: session.workspaceId,
                    windowId: session.windowId,
                    spaceId,
                    tabId: crypto.randomUUID(),
                    outsideSplits: true,
                    placesAsNewTab: false,
                }),
            )
            .catch((error: unknown) => {
                if (!(error instanceof CoreRejection)) throw error;
            })
            .finally(() => {
                if (this.enteringSpace.current === spaceId) this.enteringSpace.current = null;
                this.contents.entered();
            });
    }

    // #endregion

    // #region Actions - Cards

    /**
     * The pinned tab each Space shows in this window, for the Spaces that show
     * one rather than another tab or a Start Page on entry, as the Mac's page
     * area counts them: neighbours in a group that show the same one share a place.
     */
    public shownPins(shownSpaceId: string): Map<string, string> {
        const pins = new Map<string, string>();
        for (const space of this.spaces) {
            const tabId = this.shownTabs.get(space.id);
            const tab = tabId ? space.tabs.find((candidate) => candidate.id === tabId) : undefined;
            if (!tabId || tab?.placement !== TabPlacement.pinned) continue;
            const opensStartPage =
                tab.surface === TabSurface.webPage && !this.pages.some((page) => page.tabId === tabId);
            if (space.id === shownSpaceId || !opensStartPage) pins.set(space.id, tabId);
        }
        return pins;
    }

    /** The tab whose card will have focus when this Space is shown. */
    public tabIdIn(space: SpaceState, live: boolean): string | null {
        return live ? this.shownTabId : (this.shownTabs.get(space.id) ?? null);
    }

    /** The card arrangement for the live Space or a Space drawn in passing. */
    public cardsIn(space: SpaceState, live: boolean): SpaceCards {
        return live ? this.cards : SpaceCards.inSpace(this.window, space.id, this.tabIdIn(space, false));
    }

    /** Whether the Space must show its lock screen. */
    public isLocked(space: SpaceState): boolean {
        return (this.session.coreVersion, SpaceAccess.shared.isLocked(this.session.core, space));
    }

    /** The live web page shown for this tab, if it has one. */
    public pageFor(tabId: string): PageState | null {
        return this.pages.find((candidate) => candidate.tabId === tabId) ?? null;
    }

    /** The tab a card's address bar is drawn for. */
    public tabIn(space: SpaceState, tabId: string | null): SpaceState["tabs"][number] | undefined {
        return space.tabs.find((candidate) => candidate.id === tabId);
    }

    // #endregion
}
