import { SettingsDestination, SettingsSpaceTab, type SpaceState } from "@ohm/contracts";

import { residentNativeTabs } from "../native-tabs";
import type { SettingsTabPlace } from "./SettingsNavigation.svelte";

// #region Types

/** What one Settings tab keeps while it stays open, as the Mac's BrowserSettingsTabState does. */
export interface SettingsTabState extends SettingsTabPlace {
    readonly scrolls: Map<string, number>;
}

// #endregion

/** Remembers the Settings tabs of this window, even when another tab is showing. */
export class SettingsTabMemory {
    // #region Static Variables

    /** The Settings tabs of this window. */
    public static readonly shared = new SettingsTabMemory();

    // #endregion

    // #region Variables

    /** Each tab's navigation and page scroll positions. */
    private readonly states = new Map<string, SettingsTabState>();

    // #endregion

    // #region Constructors

    /** Starts with no Settings tabs held. */
    private constructor() {}

    // #endregion

    // #region Actions - Retaining tabs

    /** Recovers a tab's previous place or starts it on General. */
    public place(tabId: string): SettingsTabState {
        const previous = this.states.get(tabId);
        if (previous) return previous;
        const state: SettingsTabState = {
            selection: { kind: "page", destination: SettingsDestination.general },
            spaceTab: SettingsSpaceTab.appearance,
            taken: 0,
            scrolls: new Map(),
        };
        this.states.set(tabId, state);
        return state;
    }

    /** Marks the tab loaded while its Settings state lives. */
    public markResident(tabId: string): void {
        residentNativeTabs.add(tabId);
    }

    /** Releases a Settings tab's resident view state. */
    public release(tabId: string): void {
        if (this.states.delete(tabId)) residentNativeTabs.delete(tabId);
    }

    /** Forgets closed Settings tabs. */
    public forgetClosed(spaces: readonly SpaceState[]): void {
        const open = new Set(spaces.flatMap((space) => space.tabs.map((tab) => tab.id)));
        for (const id of this.states.keys()) {
            if (open.has(id)) continue;
            this.release(id);
        }
    }

    // #endregion
}
