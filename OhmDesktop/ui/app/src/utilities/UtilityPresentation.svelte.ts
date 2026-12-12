import {
    type BrandColor,
    DownloadBadge,
    type DownloadBadgeState,
    type SpaceState,
    SpaceTextTone,
    SpaceWell,
    UtilityFilter,
    type UtilityList,
    type UtilityListAnswer,
    UtilitySurface,
    UtilitySurfaceMenu,
} from "@ohm/contracts";

import { BrandColorStyle } from "../appearance/BrandColorStyle";
import { CoreAnswer } from "../core/CoreAnswer.svelte";
import { PreparedAnswer } from "../core/PreparedAnswer";
import type { Session } from "../Session";
import { UtilityListModel } from "./UtilityListModel.svelte";
import { UtilitySurfaceChoice } from "./UtilitySurfaceChoice";

/**
 * The utility lists' state a window's sidebar shares among its parts, as the
 * Mac's `BrowserUtilityPresentationState`: which list is open in place of the
 * shown Space's tabs, the search and the filter the window's Spaces share
 * while it is and that start over with each list, the list the Common Lists
 * button opens in each Space, the shown Space's downloads badge, and the
 * button the fan comes out of. A list is asked of the core before it opens
 * or takes another's place, so it appears whole, its toolbar and rows
 * together; the badge shows only the shown Space's own answer.
 */
export class UtilityPresentation {
    // #region Variables

    private readonly session: Session;
    private readonly choices = new UtilitySurfaceChoice();
    private readonly downloadBadge: CoreAnswer<DownloadBadge>;
    private shown = $state.raw<UtilitySurface | null>(null);
    private searched = $state("");
    private filtered = $state.raw<UtilityFilter>(UtilityFilter.everything);
    private trigger = $state.raw<HTMLButtonElement | null>(null);
    private choiceRevision = $state(0);
    private prepared = $state.raw<PreparedAnswer<UtilityList> | null>(null);
    private opening = 0;

    /** Advances when a file reaches this window's lists button. */
    public downloadArrival = $state(0);

    /** The list open in place of the Space's tabs, or null while its tabs show. */
    public get surface(): UtilitySurface | null {
        return this.shown;
    }

    /** Whether a list is open, which expands the Common Lists button and its fan; switching lists leaves it be. */
    public readonly isExpanded = $derived(this.shown !== null);

    /** What the open list searches for. */
    public get searchText(): string {
        return this.searched;
    }

    /** Whether an open list's search can take Find, as the Mac's utility search does. */
    public get hasSearch(): boolean {
        return this.shown !== null;
    }

    /** Whether there is a search to clear. */
    public get hasSearchText(): boolean {
        return this.searched.length > 0;
    }

    /** The filter the person chose for the open list. */
    public get filter(): UtilityFilter {
        return this.filtered;
    }

    /** The Common Lists button while it is on screen, which the fan comes out of. */
    public get triggerButton(): HTMLButtonElement | null {
        return this.trigger;
    }

    /** The Space the window shows. */
    public get space(): SpaceState | null {
        this.session.coreVersion;
        const state = this.session.core.state;
        const shownSpaceId = state.windows.get(this.session.windowId)?.shownSpaceId;
        return shownSpaceId ? (state.workspaces.get(this.session.workspaceId)?.spaces.get(shownSpaceId) ?? null) : null;
    }

    /** The list the person chose for the shown Space from the button's menu, Archive at first. */
    public get chosenSurface(): UtilitySurface {
        void this.choiceRevision;
        const space = this.space;
        return space ? this.choices.forSpace(space.id) : UtilitySurface.archive;
    }

    /** The list a press of the Common Lists button opens: Downloads while downloads finished unseen, else the one chosen. */
    public get openedSurface(): UtilitySurface {
        return (this.badge?.newCount ?? 0) > 0 ? UtilitySurface.downloads : this.chosenSurface;
    }

    /** The shown Space's downloads badge, once the core has answered for its profile. */
    public get badge(): DownloadBadgeState | null {
        const profileId = this.space?.profileId;
        return this.downloadBadge.answeredQuestion?.profileId === profileId ? this.downloadBadge.current : null;
    }

    /** The colour the badge and the fan's open list wear: the first of the shown Space's Background, as the core draws it. */
    public get badgeColor(): BrandColor {
        return this.space?.settings.paint.wells[SpaceWell.background.slot].picked.colors[0] ?? BrandColorStyle.indigo;
    }

    /** The tone the badge's count reads in over `badgeColor`, as the core draws it. */
    public get badgeTone(): SpaceTextTone {
        return this.space?.settings.paint.wells[SpaceWell.background.slot].textTone ?? SpaceTextTone.light;
    }

    // #endregion

    // #region Constructors

    public constructor(session: Session) {
        this.session = session;
        this.downloadBadge = new CoreAnswer(session, () => this.badgeQuestion());
        $effect(() => this.dismissOnPageFocus());
    }

    // #endregion

    // #region Actions - Lists

    /**
     * Opens `surface`, showing only what `filter` keeps and searching for
     * nothing, once the core has answered for it; the list open meanwhile
     * stays whole until then.
     */
    public present(surface: UtilitySurface, filter: UtilityFilter = UtilityFilter.everything): void {
        if (this.shown === surface) return;
        void this.open(surface, filter);
    }

    /** The answer the core gave `spaceId`'s `surface` before it opened, which its list shows until its own comes. */
    public preparedFor(spaceId: string, surface: UtilitySurface): UtilityListAnswer | null {
        const prepared = this.prepared;
        if (!prepared || prepared.question.spaceId !== spaceId) return null;
        return prepared.answer.surface === surface ? prepared.answer : null;
    }

    private async open(surface: UtilitySurface, filter: UtilityFilter): Promise<void> {
        const ticket = ++this.opening;
        const space = this.space;
        const question = space && UtilityListModel.question(this.session, space.id, surface, filter, "");
        const prepared = question ? await PreparedAnswer.ask(this.session.core, question).catch(() => null) : null;
        // A list asked for later, or closing the lists meanwhile, wins.
        if (ticket !== this.opening) return;
        this.prepared = prepared;
        this.shown = surface;
        this.searched = "";
        this.filtered = filter;
    }

    /** Opens `surface`, or closes it when it is the list open, as Show Downloads does. */
    public toggle(surface: UtilitySurface): void {
        if (this.shown === surface) {
            this.dismiss();
            return;
        }
        this.present(surface);
    }

    /** Opens the list a press of the Common Lists button opens, or closes the one open. */
    public toggleLists(): void {
        if (this.shown !== null) {
            this.dismiss();
            return;
        }
        this.present(this.openedSurface);
    }

    /** Closes the open list, so the Space's tabs show again. */
    public dismiss(): void {
        this.opening += 1;
        if (this.shown === null) return;
        this.shown = null;
        this.prepared = null;
        this.startOver();
    }

    /** Makes `surface` the list the Common Lists button opens in the Space `spaceId`. */
    public choose(spaceId: string, surface: UtilitySurface): void {
        this.choices.choose(spaceId, surface);
        this.choiceRevision += 1;
    }

    // #endregion

    // #region Actions - Menus

    /** What the core is asked for the Common Lists button's menu in the shown Space, or null before it shows one. */
    public surfaceMenu(): UtilitySurfaceMenu | null {
        const space = this.space;
        if (!space) return null;
        const { workspaceId, windowId } = this.session;
        return UtilitySurfaceMenu({ workspaceId, windowId, spaceId: space.id, chosen: this.chosenSurface });
    }

    // #endregion

    // #region Actions - Search

    /** Gives the open list's search the keyboard, as Find does while a list is open; answers whether one took it. */
    public focusSearch(): boolean {
        if (this.shown === null) return false;
        const field = document.querySelector<HTMLInputElement>(".utility-search-input");
        field?.focus();
        field?.select();
        return field !== null;
    }

    /** Opens `surface` showing only what `filter` keeps. */
    public chooseFilter(surface: UtilitySurface, filter: UtilityFilter): void {
        if (this.shown === surface) this.filterBy(filter);
        else this.present(surface, filter);
    }

    /** Searches the open list for `text`. */
    public search(text: string): void {
        this.searched = text;
    }

    public clearSearch(): void {
        this.searched = "";
    }

    /** Shows only what `filter` keeps. */
    public filterBy(filter: UtilityFilter): void {
        this.filtered = filter;
    }

    private startOver(): void {
        this.searched = "";
        this.filtered = UtilityFilter.everything;
    }

    // #endregion

    // #region Actions - Trigger

    /** A document reached the Common Lists control. */
    public recordDownloadArrival(): void {
        this.downloadArrival++;
    }

    /** Keeps `button` as the one the fan comes out of while it is on screen. */
    public attachTrigger(button: HTMLButtonElement): () => void {
        this.trigger = button;
        return () => {
            if (this.trigger === button) this.trigger = null;
        };
    }

    // #endregion

    // #region Actions - Window

    private badgeQuestion(): DownloadBadge | null {
        const space = this.space;
        return space ? DownloadBadge({ profileId: space.profileId }) : null;
    }

    /** A click on the page puts the list away, as the Mac's web content interaction does. */
    private dismissOnPageFocus(): (() => void) | undefined {
        if (this.shown === null) return undefined;
        const dismiss = (event: FocusEvent): void => {
            if (event.target instanceof HTMLEmbedElement) this.dismiss();
        };
        document.addEventListener("focusin", dismiss);
        return () => document.removeEventListener("focusin", dismiss);
    }

    // #endregion
}
