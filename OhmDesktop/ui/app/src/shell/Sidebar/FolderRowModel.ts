import { type FolderState, SidebarChromeLabel } from "@ohm/contracts";

import { BrandColorStyle } from "../../appearance/BrandColorStyle";
import { SpecialKey } from "../../core/SpecialKey";
import { FolderClosing } from "./FolderClosing";

// #region Types

/** Reactive inputs and actions supplied to a sidebar folder or group row. */
export interface FolderRowSource {
    readonly folder: FolderState;
    readonly renaming: boolean;
    toggle(event: MouseEvent | KeyboardEvent): void;
    closeTabs(): void;
    openActions(anchor: HTMLElement): void;
}

// #endregion

/**
 * Presentation labels, the close-all button and keyboard activation for a
 * sidebar folder or group row, as the Mac's `BrowserFolderHeaderControl`.
 */
export class FolderRowModel {
    // #region Variables

    private readonly source: FolderRowSource;

    /** The placeholder and accessible name for the folder or group's inline rename field. */
    public get renamePlaceholder(): string {
        return this.source.folder.isGroup ? SidebarChromeLabel.groupName.text : SidebarChromeLabel.folderName.text;
    }

    /** How the header's close-all button closes the folder's tabs. */
    public get closing(): FolderClosing {
        return FolderClosing.of(this.source.folder);
    }

    /** The name and tooltip of the folder or group ellipsis. */
    public get actionsLabel(): string {
        return this.source.folder.isGroup
            ? SidebarChromeLabel.groupActions.text
            : SidebarChromeLabel.folderActions.text;
    }

    /** What assistive technologies call the close-all button. */
    public get closeName(): string {
        return this.closing.accessibleName(this.source.folder);
    }

    /** The folder's color, which its surface, tinted title and plain icon wear. */
    public get tint(): string {
        return BrandColorStyle.css(this.source.folder.displayColor);
    }

    // #endregion

    // #region Constructors

    /** Creates the lightweight presentation model for one folder or group row. */
    public constructor(source: FolderRowSource) {
        this.source = source;
    }

    // #endregion

    // #region Actions - Interaction

    /** Opens or closes the folder on Return or Space when the row itself holds focus. */
    public keyDown(event: KeyboardEvent): void {
        if (this.source.renaming || event.target !== event.currentTarget) return;
        if (!SpecialKey.returnKey.matches(event) && !SpecialKey.space.matches(event)) return;
        event.preventDefault();
        this.source.toggle(event);
    }

    /** Keeps a press on a trailing control from lifting or expanding the row. */
    public stopRowGesture(event: MouseEvent): void {
        event.stopPropagation();
    }

    /** Closes the folder's tabs without toggling the row underneath. */
    public closeClicked(event: MouseEvent): void {
        event.stopPropagation();
        this.source.closeTabs();
    }

    /** Opens this folder's menu without toggling the row underneath. */
    public openActions(event: MouseEvent & { currentTarget: HTMLButtonElement }): void {
        event.stopPropagation();
        this.source.openActions(event.currentTarget);
    }

    // #endregion
}
