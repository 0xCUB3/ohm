import { type ExtensionAction, ExtensionChange, SiteControlLabel, type SpaceState } from "@ohm/contracts";

import { ExtensionStore } from "../../ExtensionStore";
import type { Session } from "../../Session";
import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";
import { ExtensionActionMenus } from "./ExtensionActionMenus";
import { type ActionPresentation, type ExtensionActionContext, ExtensionActions } from "./ExtensionActions.svelte";

// #region Types

interface SiteExtensionContext extends ExtensionActionContext {
    readonly space: SpaceState;
    readonly hasInstall: boolean;
    readonly expanded: boolean;
}

// #endregion

/** The action tiles and window commands of Site Controls' extension section. */
export class SiteExtensions {
    // #region Static Variables

    /** The single row of action tiles in BrowserSiteControlMetrics.swift:8. */
    private static readonly columns = 4;

    // #endregion

    // #region Variables

    private readonly input: SiteExtensionContext;
    private readonly session: Session;
    private readonly actions: ExtensionActions;
    private readonly menus: ExtensionActionMenus;

    /** The actions that fit before the All Extensions tile, if one is needed. */
    public get shown(): readonly ActionPresentation[] {
        const extra = this.input.hasInstall ? 1 : 0;
        return this.hasMore ? this.actions.onPage.slice(0, SiteExtensions.columns - 1 - extra) : this.actions.onPage;
    }

    /** Whether some actions do not fit in the one row. */
    public get hasMore(): boolean {
        return (
            !this.input.expanded && this.actions.onPage.length + Number(this.input.hasInstall) > SiteExtensions.columns
        );
    }

    /** How many actions remain after the preview tiles. */
    public get moreCount(): number {
        return this.actions.onPage.length - this.shown.length;
    }

    /** Whether neither an action nor a store install is offered on this page. */
    public get isEmpty(): boolean {
        return this.actions.onPage.length === 0 && !this.input.hasInstall;
    }

    // #endregion

    // #region Constructors

    /** Draws the prepared actions for the current document, with its window's menus. */
    public constructor(
        input: SiteExtensionContext,
        session: Session,
        menus: CoreMenuPresenter,
        prepared: readonly ExtensionAction[],
    ) {
        this.input = input;
        this.session = session;
        this.menus = new ExtensionActionMenus(session, menus);
        this.actions = new ExtensionActions(session, input, prepared);
    }

    // #endregion

    // #region Actions - Tiles

    /** The core's title for pinning or unpinning this tile. */
    public pinTitle(action: ActionPresentation): string {
        return (action.pinned ? SiteControlLabel.unpinExtension : SiteControlLabel.pinExtension).text;
    }

    /** Changes the pin through the core, then refreshes the visible action lists. */
    public async pin(action: ActionPresentation): Promise<void> {
        const change = action.pinned ? ExtensionChange.Unpin : ExtensionChange.Pin;
        if (await ExtensionStore.shared.change(this.session, this.input.space.id, action.id, change))
            ExtensionStore.shared.changedHere();
    }

    /** Opens the core's menu on the window's menu layer. */
    public menu(event: MouseEvent, action: ActionPresentation): void {
        void this.menus.open(event, this.input.space, action, () => this.input.pageId);
    }

    /** Captures the anchor before Site Controls closes and returns the action to run afterwards. */
    public anchored(action: ActionPresentation, element: Element): () => void {
        const bounds = element.getBoundingClientRect();
        const { pageId } = this.input;
        return () => void this.actions.run(action, pageId, bounds);
    }

    // #endregion
}
