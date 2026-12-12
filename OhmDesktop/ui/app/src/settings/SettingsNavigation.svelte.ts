import { untrack } from "svelte";

import { LookChoices, type SettingsDestination as SettingsPageDestination, SettingsSpaceTab } from "@ohm/contracts";
import { CoreRejection } from "@ohm/core-client";

import { PreparedAnswer } from "../core/PreparedAnswer";
import type { Session } from "../Session";
import { LinkPreferencesAdoption } from "./LinkPreferencesAdoption.svelte";
import { SettingsPageModel, type SettingsPageQuestion } from "./SettingsPageModel.svelte";
import { type SettingsDestination as SettingsSelection, SettingsRequests } from "./SettingsRequests.svelte";

// #region Types

/**
 * Opens another page of Settings inside the tab, as a navigation row
 * (`SettingsDestinationControl`) does, or a tab of a Space's page, as a row
 * of a Space (`SettingsSpaceLinksControl`) does.
 */
export interface SettingsPageNavigator {
    showPage(destination: SettingsPageDestination): void;
    showSpace(spaceId: string, tab: SettingsSpaceTab): void;
}

/** What a Settings tab keeps of where it is while it stays open: its page, its Space page's tab, its last request. */
export interface SettingsTabPlace {
    selection: SettingsSelection;
    spaceTab: SettingsSpaceTab;
    taken: number;
}

// #endregion

/**
 * Where one Settings tab is, as the Mac's BrowserSettingsTabState keeps its
 * selection: the page or Space page it shows and the tab a Space's page
 * shows. A page the core describes, and a tab of a Space's page it
 * describes, is asked of the core before it takes the place of the one shown,
 * so the page shown stays whole until the next one's answer is in, and then
 * its title and rows change together; a tab drawn by hand changes at once,
 * except a Space's Appearance tab, whose look's choices (`LookChoices`) are
 * asked first in the same way, so it too is whole from its first frame. Settings itself shows once its first page is in. The tab takes
 * the requests the window makes of it (`SettingsRequests`).
 */
export class SettingsNavigation implements SettingsPageNavigator {
    // #region Variables

    private readonly session: Session;
    private readonly kept: SettingsTabPlace;
    private readonly tabId: string;
    private readonly links: LinkPreferencesAdoption;
    private shown: SettingsSelection;
    private prepared = $state.raw<PreparedAnswer<SettingsPageQuestion> | null>(null);
    private preparedChoices = $state.raw<PreparedAnswer<LookChoices> | null>(null);
    private shownTab: SettingsSpaceTab;
    private ready = $state(false);
    private asked = 0;

    /** What the tab shows. */
    public get selection(): SettingsSelection {
        return this.shown;
    }

    /**
     * The answer the core gave for the page shown, or for the tab a Space's
     * page shows, where the core describes it, which the page starts from.
     */
    public get preparedPage(): PreparedAnswer<SettingsPageQuestion> | null {
        return this.prepared;
    }

    /** The core's answer for the look of the Space page shown, asked before its Appearance tab showed, or null. */
    public get preparedLook(): PreparedAnswer<LookChoices> | null {
        return this.preparedChoices;
    }

    /** The tab a Space's page shows, kept as the selection moves between Spaces. */
    public get spaceTab(): SettingsSpaceTab {
        return this.shownTab;
    }

    /** Whether the first page is in, before which Settings shows nothing rather than an empty page. */
    public get isReady(): boolean {
        return this.ready;
    }

    // #endregion

    // #region Constructors

    /** The navigation of the Settings tab `tabId`, which keeps where it is in `kept` while it stays open. */
    public constructor(session: Session, tabId: string, kept: SettingsTabPlace) {
        this.session = session;
        this.tabId = tabId;
        this.kept = kept;
        this.links = new LinkPreferencesAdoption(session);
        this.shown = $state.raw(kept.selection);
        this.shownTab = $state.raw(kept.spaceTab);
        this.show(kept.selection);
        $effect(() => this.takeRequest());
    }

    // #endregion

    // #region Actions - Showing

    /** Shows `selection` on `tab`, once the core has answered for it where it describes what shows. */
    public show(selection: SettingsSelection, tab: SettingsSpaceTab = this.shownTab): void {
        void this.reach(selection, tab);
    }

    /** Shows Settings' `destination` page, once the core has answered for it where it describes the page. */
    public showPage(destination: SettingsPageDestination): void {
        this.show({ kind: "page", destination });
    }

    /** Shows `tab` of the page of the Space `spaceId`, once what it shows is in. */
    public showSpace(spaceId: string, tab: SettingsSpaceTab): void {
        this.show({ kind: "space", spaceId }, tab);
    }

    /** Shows `tab` on a Space's page, now and as the selection moves between Spaces, once what it shows is in. */
    public showSpaceTab(tab: SettingsSpaceTab): void {
        this.show(this.shown, tab);
    }

    /**
     * Shows `selection` on `tab` once the answers for what shows are in. A
     * question the core refuses shows without its answer; any other failure,
     * such as an answer that cannot be read, was reported where it happened
     * and leaves the page shown as it is.
     */
    private async reach(selection: SettingsSelection, tab: SettingsSpaceTab): Promise<void> {
        const ticket = ++this.asked;
        const [prepared, choices] = await Promise.all([
            this.prepare(selection, tab).catch(SettingsNavigation.refusedAsNone),
            this.prepareChoices(selection, tab).catch(SettingsNavigation.refusedAsNone),
        ]);
        // A later choice made meanwhile wins, so a slow answer never takes the page back.
        if (ticket !== this.asked) return;
        this.kept.selection = selection;
        this.kept.spaceTab = tab;
        this.shown = selection;
        this.shownTab = tab;
        this.prepared = prepared;
        this.preparedChoices = choices;
        this.ready = true;
    }

    /** No answer for a question the core refused; any other failure goes on. */
    private static refusedAsNone(error: unknown): null {
        if (error instanceof CoreRejection) return null;
        throw error;
    }

    /**
     * The core's answer for `selection`'s page, or for `tab` of a Space's
     * page, where the core describes it; what is drawn by hand needs none,
     * and the page shown keeps the answer it has.
     */
    private async prepare(
        selection: SettingsSelection,
        tab: SettingsSpaceTab,
    ): Promise<PreparedAnswer<SettingsPageQuestion> | null> {
        if (selection === this.shown && tab === this.shownTab && this.prepared) return this.prepared;
        const question = this.question(selection, tab);
        if (!question) return null;
        await this.links.adopted();
        return SettingsPageModel.prepare(this.session, question);
    }

    /** What the core is asked for `selection`'s page, or for `tab` of a Space's page, or null where the core describes neither. */
    private question(selection: SettingsSelection, tab: SettingsSpaceTab): SettingsPageQuestion | null {
        const destination = "destination" in selection ? selection.destination : null;
        if (destination) {
            return SettingsPageModel.describes(destination)
                ? SettingsPageModel.destinationQuestion(this.session, destination)
                : null;
        }
        const spaceId = "spaceId" in selection ? selection.spaceId : null;
        if (!spaceId || !SettingsPageModel.describesTab(tab)) return null;
        return SettingsPageModel.spaceTabQuestion(this.session, tab, spaceId);
    }

    /** What the core answers for the look of `selection`'s Space where `tab` is its Appearance, which needs it first. */
    private async prepareChoices(
        selection: SettingsSelection,
        tab: SettingsSpaceTab,
    ): Promise<PreparedAnswer<LookChoices> | null> {
        const spaceId = "spaceId" in selection ? selection.spaceId : null;
        if (!spaceId || tab !== SettingsSpaceTab.appearance) return null;
        const space = this.session.core.state.space(this.session.workspaceId, spaceId);
        return space ? PreparedAnswer.ask(this.session.core, LookChoices({ look: space.settings.look })) : null;
    }

    /** Takes a request the window made of this tab, once, as the Mac's tab takes a newer request only. */
    private takeRequest(): void {
        const asked = SettingsRequests.shared.current;
        untrack(() => {
            if (!asked || asked.tabId !== this.tabId || asked.revision <= this.kept.taken) return;
            this.kept.taken = asked.revision;
            // A request for a Space's page may name its tab, as Extensions does.
            const tab = "tab" in asked.destination ? SettingsSpaceTab.named(asked.destination.tab) : undefined;
            this.show(asked.destination, tab ?? this.shownTab);
        });
    }

    // #endregion
}
