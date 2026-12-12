import { untrack } from "svelte";
import { SvelteMap } from "svelte/reactivity";

import { SidebarTabAction, SidebarTabActionChoice, type SidebarTabControl, SidebarTabControls } from "@ohm/contracts";

import { residentNativeTabs } from "../../native-tabs";
import type { Session } from "../../Session";
import type { CoreMenuPresenter } from "../ContextMenu/CoreMenuPresenter";
import type { SidebarSource } from "./SidebarModel.svelte";

/** The core's dismissal controls for the visible sidebar, as in BrowserSidebarTabTrailingControl. */
export class SidebarTabControlsModel {
    // #region Static Variables

    /** A second click on Unload must never delete the saved tab. */
    private static readonly deleteHold = 600;

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly source: SidebarSource;
    private readonly menus: CoreMenuPresenter;
    private readonly deleteTimers = new SvelteMap<string, ReturnType<typeof setTimeout>>();
    private answer = $state.raw<{ spaceId: string; controls: ReadonlyMap<string, SidebarTabControl> } | null>(null);

    /** Refresh on organization, residency and preference changes, rather than on page progress or title changes. */
    private readonly revision = $derived.by(() => {
        void this.session.coreVersion;
        const placements = this.source.space.tabs.map((tab) => tab.id + ":" + tab.placement.name);
        const loaded = [...this.source.pagesByTab.keys()].sort();
        const native = [...residentNativeTabs].sort();
        const preferences = [...this.session.state.workspaces.values()].map(
            (workspace) => workspace.appPreferences?.unloadedSavedTabsStay,
        );
        const { id, settings } = this.source.space;
        const unlocked = this.session.state.spaceAccess.get(id)?.isUnlocked;
        return [
            id,
            settings.requiresAuthentication,
            unlocked,
            ...placements,
            ...loaded,
            ...native,
            ...preferences,
        ].join("|");
    });

    // #endregion

    // #region Constructors

    public constructor(session: Session, source: SidebarSource, menus: CoreMenuPresenter) {
        this.session = session;
        this.source = source;
        this.menus = menus;

        $effect(() => {
            const revision = this.revision;
            untrack(() => void this.refresh(revision));
        });
        $effect(() => () => {
            for (const timer of this.deleteTimers.values()) clearTimeout(timer);
        });
    }

    // #endregion

    // #region Actions - Presenting

    /** The button now shown for this tab, after any hold following an unload. */
    public button(tabId: string): SidebarTabAction | null {
        const action = this.control(tabId)?.button ?? null;
        return action === SidebarTabAction.delete && this.holdsDelete(tabId) ? null : action;
    }

    /** Whether the row is still guarding the completed unload against a double-click. */
    public holdsDelete(tabId: string): boolean {
        return this.deleteTimers.has(tabId);
    }

    /** Runs the action the person saw on the button. */
    public press(tabId: string, action: SidebarTabAction): void {
        if (this.button(tabId) !== action) return;
        if (action === SidebarTabAction.unload) this.holdDelete(tabId);
        this.choose(tabId, action, false);
    }

    /** Dismisses as the Mac's middle click does, with no delete gesture. */
    public middleClick(tabId: string): void {
        const action = this.control(tabId)?.middleClick;
        if (action) this.choose(tabId, action, true);
    }

    private control(tabId: string): SidebarTabControl | undefined {
        return this.answer?.spaceId === this.source.space.id ? this.answer.controls.get(tabId) : undefined;
    }

    private choose(tabId: string, action: SidebarTabAction, middleClick: boolean): void {
        this.menus.choose(
            SidebarTabActionChoice({
                workspaceId: this.session.workspaceId,
                spaceId: this.source.space.id,
                tabId,
                action,
                middleClick,
                isNativeResident: residentNativeTabs.has(tabId),
            }),
        );
    }

    private holdDelete(tabId: string): void {
        clearTimeout(this.deleteTimers.get(tabId));
        this.deleteTimers.set(
            tabId,
            setTimeout(() => this.deleteTimers.delete(tabId), SidebarTabControlsModel.deleteHold),
        );
    }

    private async refresh(revision: string): Promise<void> {
        const { workspaceId, windowId } = this.session;
        const spaceId = this.source.space.id;
        const controls = await this.session.core
            .query(
                SidebarTabControls({ workspaceId, windowId, spaceId, residentNativeTabIds: [...residentNativeTabs] }),
            )
            .catch(() => null);
        if (controls && this.revision === revision)
            this.answer = { spaceId, controls: new Map(controls.map((control) => [control.tabId, control])) };
    }

    // #endregion
}
