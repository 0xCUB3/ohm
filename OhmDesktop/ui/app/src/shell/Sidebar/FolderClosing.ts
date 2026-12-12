import { FolderMenuAction, type FolderState, SidebarChromeLabel, TextFormat } from "@ohm/contracts";

/**
 * What a folder header's close-all button does, as the Mac's
 * `BrowserFolderCloseAllButton` decides it: a saved folder's loaded tabs
 * unload and stay saved, and a group's or an open folder's tabs go to the
 * archive. The core's folder menu action does the closing.
 */
export class FolderClosing {
    // #region Static Variables

    public static readonly unloading = new FolderClosing(
        true,
        "minus",
        SidebarChromeLabel.unloadAllTabs,
        SidebarChromeLabel.unloadAllTabsIn,
        FolderMenuAction.unloadAllTabs,
        (tabIds, isLoaded) => tabIds.some(isLoaded),
    );

    public static readonly archiving = new FolderClosing(
        false,
        "archivebox",
        SidebarChromeLabel.archiveAllTabs,
        SidebarChromeLabel.archiveAllTabsIn,
        FolderMenuAction.archiveTabs,
        (tabIds) => tabIds.length > 0,
    );

    public static readonly all: readonly FolderClosing[] = [FolderClosing.unloading, FolderClosing.archiving];

    // #endregion

    // #region Variables

    /** The button's symbol. */
    public readonly symbol: string;
    /** The core's folder menu action that closes the tabs. */
    public readonly action: FolderMenuAction;
    private readonly forSavedFolders: boolean;
    private readonly title: SidebarChromeLabel;
    private readonly label: SidebarChromeLabel;
    private readonly closes: (tabIds: readonly string[], isLoaded: (tabId: string) => boolean) => boolean;

    /** The button's tooltip. */
    public get tooltip(): string {
        return this.title.text;
    }

    // #endregion

    // #region Constructors

    private constructor(
        forSavedFolders: boolean,
        symbol: string,
        title: SidebarChromeLabel,
        label: SidebarChromeLabel,
        action: FolderMenuAction,
        closes: (tabIds: readonly string[], isLoaded: (tabId: string) => boolean) => boolean,
    ) {
        this.forSavedFolders = forSavedFolders;
        this.symbol = symbol;
        this.title = title;
        this.label = label;
        this.action = action;
        this.closes = closes;
    }

    // #endregion

    // #region Actions - Reading

    /** How `folder`'s header closes its tabs. */
    public static of(folder: FolderState): FolderClosing {
        const durable = folder.location.isDurable;
        return FolderClosing.all.find((closing) => closing.forSavedFolders === durable) ?? FolderClosing.archiving;
    }

    /** Whether the folder holding `tabIds` has any to close, so its header offers the button. */
    public hasTabsToClose(tabIds: readonly string[], isLoaded: (tabId: string) => boolean): boolean {
        return this.closes(tabIds, isLoaded);
    }

    /** What assistive technologies call the button on `folder`'s header. */
    public accessibleName(folder: FolderState): string {
        return TextFormat.shared.format(this.label.text, [folder.title]);
    }

    // #endregion
}
