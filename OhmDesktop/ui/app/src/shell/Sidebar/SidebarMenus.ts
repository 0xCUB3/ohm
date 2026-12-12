import {
    FolderContextMenu,
    SelectionContextMenu,
    type SelectionMenuAction,
    SelectionMenuChoice,
    SelectionPreview,
    SidebarBackgroundMenu,
    SpaceHeaderMenu,
    SpacePickerOhmMenu,
    SplitGroupContextMenu,
    SplitGroupMenuAction,
    SplitGroupMenuChoice,
    TabContextMenu,
} from "@ohm/contracts";

import { residentNativeTabs } from "../../native-tabs";
import type { Session } from "../../Session";
import type { CoreMenuPresenter, MenuQuestion } from "../ContextMenu/CoreMenuPresenter";
import { PageTabSharing } from "../TabStatus/PageTabSharing.svelte";
import { SidebarItem } from "./SidebarItem";
import type { WindowSidebar } from "./WindowSidebar.svelte";

/**
 * The sidebar's menus, each the core's answer to the question this asks, as
 * the Mac's sidebar shows its rows' menus: a tab's, a folder's, a split's,
 * the Space header's actions and the empty area's. A row the engaged
 * selection holds offers the selection's menu instead of its own, as the
 * Mac's right click does; a row it does not hold lets the selection go and
 * offers its own. This is the one place that choice is made.
 */
export class SidebarMenus {
    // #region Variables

    private readonly session: Session;
    private readonly sidebar: WindowSidebar;

    /** What shows the window's menus, which the sidebar's lists, address field and extensions open theirs on too. */
    public readonly presenter: CoreMenuPresenter;

    // #endregion

    // #region Constructors

    public constructor(session: Session, sidebar: WindowSidebar, presenter: CoreMenuPresenter) {
        this.session = session;
        this.sidebar = sidebar;
        this.presenter = presenter;
    }

    // #endregion

    // #region Actions - Rows

    /** The menu of a tab's row or pinned tile, right-clicked. */
    public tab(event: MouseEvent, spaceId: string, tabId: string): void {
        const { workspaceId, windowId } = this.session;
        const layoutDirection = this.presenter.layoutDirection;
        const isShared = PageTabSharing.shared.tabTakesPart(this.session, tabId);
        const isNativeResident = residentNativeTabs.has(tabId);
        this.row(
            event,
            spaceId,
            SidebarItem.tab(tabId),
            TabContextMenu({ workspaceId, windowId, spaceId, tabId, layoutDirection, isShared, isNativeResident }),
        );
    }

    /** The folder or group menu from its header's ellipsis. */
    public folderActions(anchor: Element, spaceId: string, folderId: string): void {
        const { workspaceId, windowId } = this.session;
        const own = FolderContextMenu({ workspaceId, windowId, spaceId, folderId });
        this.presenter.openBelow(anchor, this.rowQuestion(spaceId, SidebarItem.folder(folderId), own));
    }

    /** The menu of a folder's or group's header, right-clicked. */
    public folder(event: MouseEvent, spaceId: string, folderId: string): void {
        const { workspaceId, windowId } = this.session;
        this.row(
            event,
            spaceId,
            SidebarItem.folder(folderId),
            FolderContextMenu({ workspaceId, windowId, spaceId, folderId }),
        );
    }

    /**
     * The menu of a split's header, right-clicked, whose first member stands
     * for the split in the selection.
     */
    public splitGroup(event: MouseEvent, spaceId: string, groupId: string, firstMemberId: string): void {
        const { workspaceId, windowId } = this.session;
        const question = SplitGroupContextMenu({ workspaceId, windowId, spaceId, groupId });
        this.row(event, spaceId, SidebarItem.tab(firstMemberId), question);
    }

    /** The split's own menu, from the button at the end of its header. */
    public splitGroupActions(anchor: Element, spaceId: string, groupId: string, firstMemberId: string): void {
        const { workspaceId, windowId } = this.session;
        const own = SplitGroupContextMenu({ workspaceId, windowId, spaceId, groupId });
        this.presenter.openBelow(anchor, this.rowQuestion(spaceId, SidebarItem.tab(firstMemberId), own));
    }

    /** The Space header's actions, from the button beside its name. */
    public spaceActions(anchor: Element, spaceId: string): void {
        const { workspaceId, windowId } = this.session;
        this.presenter.openBelow(
            anchor,
            SpaceHeaderMenu({ workspaceId, windowId, spaceId, tidyIsReady: false, canTidy: false }),
        );
    }

    /** The Space switcher ohm's menu (Move Left / Move Right), right-clicked. */
    public spacePickerOhm(event: MouseEvent, spaceId: string): void {
        const { workspaceId, windowId } = this.session;
        this.presenter.openAt(event, SpacePickerOhmMenu({ workspaceId, windowId, spaceId }));
    }

    /** The menu of the sidebar's empty area, right-clicked on the area itself rather than a row in it. */
    public background(event: MouseEvent, spaceId: string): void {
        if (event.target !== event.currentTarget) return;
        const { workspaceId, windowId } = this.session;
        this.presenter.openAt(event, SidebarBackgroundMenu({ workspaceId, windowId, spaceId }));
    }

    /**
     * Offers `own`, the menu of the row `item` names, or the selection's
     * menu when the engaged selection holds the row; a selection that does
     * not hold it goes.
     */
    private row(event: MouseEvent, spaceId: string, item: string, own: MenuQuestion): void {
        this.presenter.openAt(event, this.rowQuestion(spaceId, item, own));
    }

    private rowQuestion(spaceId: string, item: string, own: MenuQuestion): MenuQuestion {
        const picked = this.sidebar.selection.pickedWith(item);
        if (!picked) this.sidebar.selection.clear();
        return picked ? this.selectionQuestion(spaceId, picked) : own;
    }

    /** The selection's menu, over the tabs and folders `picked` names. */
    private selectionQuestion(spaceId: string, picked: readonly string[]): MenuQuestion {
        const named = picked.map(SidebarItem.parts);
        const { workspaceId, windowId } = this.session;
        return SelectionContextMenu({
            workspaceId,
            windowId,
            spaceId,
            tabIds: named.filter(({ kind }) => !kind.opensList).map(({ id }) => id),
            folderIds: named.filter(({ kind }) => kind.opensList).map(({ id }) => id),
        });
    }

    // #endregion

    // #region Actions - Gestures

    /**
     * Does what the selection menu's row `action` does to `picked`, as the
     * selection's keys do on the Mac: Ctrl+C copies, Ctrl+D duplicates,
     * Ctrl+Backspace deletes and Ctrl+W archives the picks. The picks belong
     * to the Space they were made in; one the window left meanwhile lets them go.
     */
    public async actOnSelection(picked: readonly string[], action: SelectionMenuAction): Promise<void> {
        const spaceId = this.sidebar.spaceId;
        if (!spaceId) return;
        const expected = this.sidebar.selection.revision;
        const { workspaceId } = this.session;
        const parts = picked.map(SidebarItem.parts);
        const picks = await this.session.core.query(
            SelectionPreview({
                workspaceId,
                spaceId,
                tabIds: parts.filter(({ kind }) => !kind.opensList).map(({ id }) => id),
                folderIds: parts.filter(({ kind }) => kind.opensList).map(({ id }) => id),
            }),
        );
        if (this.sidebar.spaceId !== spaceId || this.sidebar.selection.changedSince(expected)) return;
        this.presenter.choose(SelectionMenuChoice({ workspaceId, spaceId, selection: picks.selection, action }));
    }

    /** A middle click on a split's header closes it, as its menu's Close Split does, where the menu offers it. */
    public closeSplit(event: MouseEvent, spaceId: string, groupId: string): void {
        if (event.button !== 1) return;
        const { workspaceId } = this.session;
        this.presenter.choose(
            SplitGroupMenuChoice({ workspaceId, spaceId, groupId, action: SplitGroupMenuAction.closeSplit }),
        );
    }

    // #endregion
}
