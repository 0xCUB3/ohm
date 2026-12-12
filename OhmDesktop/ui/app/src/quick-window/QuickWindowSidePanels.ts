import {
    EnginePresentationResponder,
    SidebarChromeLabel,
    SidePanelRequest,
    type SidePanelRequested,
} from "@ohm/contracts";

import { WindowNotices } from "../WindowNotices";

/** A Quick Window tells the person where its extension's panel can open. */
export class QuickWindowSidePanels extends EnginePresentationResponder {
    // #region Actions - Presenting

    public override sidePanelRequested(report: SidePanelRequested): void {
        if (report.request === SidePanelRequest.Close) return;
        WindowNotices.shared.post({
            message: SidebarChromeLabel.sidePanelNeedsMainWindow.text,
            symbol: "sidebar.right",
        });
    }

    // #endregion
}
