import { MenuLabel, SidebarChromeLabel } from "@ohm/contracts";

import type { TabStatusSource } from "./TabStatusSource";

/**
 * Something a tab's status mark does, as the Mac's `BrowserTabStatusAction`:
 * the action of a mark's button, with its title and symbol. Going to the
 * other tab of a sharing needs to know which tab that is, as the Mac's
 * `sharingCounterpart` does, which the Windows tab status source doesn't
 * report yet, so the marks offer only what they can do here.
 */
export class TabStatusAction {
    // #region Static Variables

    public static readonly mute = new TabStatusAction(SidebarChromeLabel.muteTab.text, "speaker.slash", (tab) =>
        tab.setMuted(true),
    );

    public static readonly unmute = new TabStatusAction(SidebarChromeLabel.unmuteTab.text, "speaker.wave.2", (tab) =>
        tab.setMuted(false),
    );

    public static readonly stopSharing = new TabStatusAction(MenuLabel.stopSharing.text, "stop.circle", (tab) =>
        tab.stopSharing(),
    );

    // #endregion

    // #region Variables

    public readonly title: string;
    public readonly symbol: string;
    private readonly perform: (tab: TabStatusSource) => void;

    // #endregion

    // #region Constructors

    private constructor(title: string, symbol: string, perform: (tab: TabStatusSource) => void) {
        this.title = title;
        this.symbol = symbol;
        this.perform = perform;
    }

    // #endregion

    // #region Actions - Running

    /** Does the action for the tab. */
    public run(tab: TabStatusSource): void {
        this.perform(tab);
    }

    // #endregion
}
