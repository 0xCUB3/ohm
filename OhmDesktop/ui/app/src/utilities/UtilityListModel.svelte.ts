import { untrack } from "svelte";

import {
    type SpaceState,
    type UtilityFilter,
    UtilityFilterMenu,
    UtilityLabel,
    UtilityList,
    type UtilityListAnswer,
    UtilitySurface,
} from "@ohm/contracts";
import { motion } from "@ohm/design";

import { Presence } from "../animation/Presence";
import { Timed } from "../animation/Timed";
import { CoreAnswer } from "../core/CoreAnswer.svelte";
import { KeyboardKey } from "../core/KeyboardKey";
import type { Downloads } from "../Downloads.svelte";
import type { Session } from "../Session";
import type { CoreMenuPresenter } from "../shell/ContextMenu/CoreMenuPresenter";
import { UtilityAnswerView } from "./UtilityAnswerView";
import type { UtilityPresentation } from "./UtilityPresentation.svelte";
import { UtilityRowView } from "./UtilityRowView";
import type { UtilityView } from "./UtilityView";

/**
 * One Space's utility list in its sidebar page, matching the Mac's
 * `BrowserSidebarUtilityCoordinator`: it asks the core's `UtilityList` for the
 * window's open list, search and filter, waits out typing before it searches,
 * asks again each minute so the time sections move on, acknowledges the
 * Space's downloads while Downloads shows them, and offers its filter menu.
 */
export class UtilityListModel {
    // #region Static Variables

    private static readonly searchDebounceMs = 60;
    private static readonly clockRefreshMs = 60_000;

    // #endregion

    // #region Variables

    /** The components that draw the list's rows. */
    public readonly rows: UtilityRowView;
    private readonly session: Session;
    private readonly presentation: UtilityPresentation;
    private readonly space: SpaceState;
    private readonly downloads: Downloads | null;
    private readonly menus: CoreMenuPresenter;
    private readonly answers: UtilityAnswerView;
    private readonly answer: CoreAnswer<UtilityList>;
    /** The list this one opened as, which it keeps showing while it closes. */
    private readonly opened: UtilitySurface;
    private debouncedSearch = $state("");

    /** The first unread download while the list is visible, stable across progress reports. */
    private readonly unacknowledged = $derived.by(() => {
        if (this.presentation.surface !== UtilitySurface.downloads || !this.downloads) return null;
        return (
            this.session.state.downloads.find(
                (download) => download.profileId === this.space.profileId && !download.isAcknowledged,
            )?.id ?? null
        );
    });

    /** The list shown. */
    public get surface(): UtilitySurface {
        return this.presentation.surface ?? this.opened;
    }

    /** What the list draws below its toolbar, once the core answered for the list shown. */
    public readonly body = $derived.by((): UtilityView | null => {
        const answer = this.currentAnswer;
        return answer !== null ? this.answers.of(answer) : null;
    });

    /** The filter the core applied, which it may have reset for this list. */
    public get activeFilter(): UtilityFilter {
        return this.currentAnswer?.filter ?? this.presentation.filter;
    }

    /** The search field's clear button's label. */
    public get clearSearchLabel(): string {
        return UtilityLabel.clearSearch.text;
    }

    /** The core's latest answer, while it is for the list shown, or else the one the list opened with. */
    private get currentAnswer(): UtilityListAnswer | null {
        const latest = this.answer.current;
        if (latest !== null && latest.surface === this.surface) return latest;
        return this.presentation.preparedFor(this.space.id, this.surface);
    }

    // #endregion

    // #region Constructors

    /** The list of `space` for `presentation`'s open list, whose menus open on the window's `menus`. */
    public constructor(
        session: Session,
        presentation: UtilityPresentation,
        space: SpaceState,
        downloads: Downloads | null,
        menus: CoreMenuPresenter,
    ) {
        this.session = session;
        this.presentation = presentation;
        this.space = space;
        this.downloads = downloads;
        this.menus = menus;
        this.opened = presentation.surface ?? UtilitySurface.archive;
        this.rows = new UtilityRowView(session, space, downloads, menus);
        this.answers = new UtilityAnswerView(this);
        this.answer = new CoreAnswer(session, () => this.question());
        $effect(() => this.debounceSearch());
        $effect(() => this.tickClock());
        $effect(() => this.acknowledgeDownloads());
    }

    // #endregion

    // #region Actions - Presentation

    /** Moves the search toolbar in from the trailing edge of the sidebar. */
    public fromEdge(node: Element): ReturnType<typeof Presence.transition> {
        if (Timed.reducesMotion()) return { duration: 0 };
        const travel = node.getBoundingClientRect().width * (node.matches(":dir(rtl)") ? -1 : 1);
        return Presence.transition(node, { pose: { x: travel, opacity: 0 }, timing: motion.floatingPane });
    }

    public fade(node: Element): ReturnType<typeof Presence.transition> {
        if (Timed.reducesMotion()) return { duration: 0 };
        return Presence.transition(node, { pose: { opacity: 0 }, timing: motion.floatingPane });
    }

    // #endregion

    // #region Actions - Toolbar

    /** Escape clears a search before anything else hears it. */
    public handleSearchKeydown(event: KeyboardEvent): void {
        if (!KeyboardKey.escape.matches(event) || !this.presentation.hasSearchText) return;
        event.preventDefault();
        this.presentation.clearSearch();
    }

    /** Offers the list's filters below `button`, and Clear History where the list has it, as the core answers them. */
    public openFilterMenu(button: HTMLButtonElement): void {
        const { workspaceId, windowId } = this.session;
        this.menus.openBelow(
            button,
            UtilityFilterMenu({
                workspaceId,
                windowId,
                spaceId: this.space.id,
                surface: this.surface,
                filter: this.activeFilter,
            }),
        );
    }

    // #endregion

    // #region Actions - Dismissal

    /** A click on the list's own blank space, not on a row, puts the list away. */
    public dismissIfBlank(event: MouseEvent): void {
        if (event.target === event.currentTarget) this.presentation.dismiss();
    }

    /** Escape closes the list after its search has cleared and its filter menu is closed. */
    public dismissFromKey(event: KeyboardEvent): void {
        if (event.defaultPrevented || !KeyboardKey.escape.matches(event) || this.menus.showsMenu) return;
        event.preventDefault();
        event.stopPropagation();
        this.presentation.dismiss();
    }

    // #endregion

    // #region Actions - Asking

    /** What the core is asked for `spaceId`'s `surface`, showing what `filter` keeps and matching `searchText`, now. */
    public static question(
        session: Session,
        spaceId: string,
        surface: UtilitySurface,
        filter: UtilityFilter,
        searchText: string,
    ): UtilityList {
        const now = new Date();
        const localMidnight = new Date(now.getFullYear(), now.getMonth(), now.getDate());
        return UtilityList({
            workspaceId: session.workspaceId,
            spaceId,
            surface,
            filter,
            searchText,
            now,
            localMidnight,
            utcOffsetMinutes: -now.getTimezoneOffset(),
        });
    }

    private question(): UtilityList | null {
        const surface = this.presentation.surface;
        if (surface === null) return null;
        return UtilityListModel.question(
            this.session,
            this.space.id,
            surface,
            this.presentation.filter,
            this.debouncedSearch,
        );
    }

    private debounceSearch(): (() => void) | undefined {
        const text = this.presentation.searchText;
        if (text.length === 0) {
            this.debouncedSearch = text;
            return undefined;
        }
        const timer = setTimeout(() => {
            this.debouncedSearch = text;
        }, UtilityListModel.searchDebounceMs);
        return () => clearTimeout(timer);
    }

    private tickClock(): () => void {
        const timer = setInterval(() => {
            this.answer.refresh();
        }, UtilityListModel.clockRefreshMs);
        return () => clearInterval(timer);
    }

    private acknowledgeDownloads(): void {
        if (!this.unacknowledged) return;
        untrack(() => this.downloads?.acknowledge(this.space.profileId));
    }

    // #endregion
}
