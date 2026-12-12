import { MenuLabel, RenameTab, SidebarChromeLabel, type TabState } from "@ohm/contracts";

import type { Session } from "../Session";

/** Notifies the dialog host once the pinned-tab rename finishes or cancels. */
export interface PinnedTabRenameHost {
    done(): void;
}

/** Holds the draft title and confirmation for renaming a pinned tab in a dialog. */
export class PinnedTabRenameModel {
    // #region Variables

    private readonly session: Session;
    private readonly spaceId: string;
    private readonly tab: TabState;
    private readonly host: PinnedTabRenameHost;

    /** The title currently typed into the dialog field. */
    public title: string;

    /** The dialog heading. */
    public get heading(): string {
        return SidebarChromeLabel.renameTab.text;
    }

    /** The primary confirm button label. */
    public get confirmLabel(): string {
        return MenuLabel.rename.text;
    }

    /** The secondary cancel button label. */
    public get cancelLabel(): string {
        return SidebarChromeLabel.cancel.text;
    }

    /** The input field's placeholder and accessible name. */
    public get fieldLabel(): string {
        return SidebarChromeLabel.tabName.text;
    }

    // #endregion

    // #region Constructors

    /** Prepares a pinned-tab rename dialog seeded with `tab`'s current display title. */
    public constructor(session: Session, spaceId: string, tab: TabState, host: PinnedTabRenameHost) {
        this.session = session;
        this.spaceId = spaceId;
        this.tab = tab;
        this.host = host;
        this.title = $state(tab.displayTitle);
    }

    // #endregion

    // #region Actions - Rename

    /** Sends the rename command to the core and closes the dialog. */
    public commit(): void {
        void this.session.core.sendQuietly(
            RenameTab({
                workspaceId: this.session.workspaceId,
                spaceId: this.spaceId,
                tabId: this.tab.id,
                title: this.title,
            }),
        );
        this.host.done();
    }

    /** Dismisses the dialog without renaming the tab. */
    public cancel(): void {
        this.host.done();
    }

    // #endregion
}
