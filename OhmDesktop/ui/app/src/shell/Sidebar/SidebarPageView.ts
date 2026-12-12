import {
    type FolderState,
    type ShownCards,
    type SidebarList,
    type SidebarRow,
    type SpaceState,
    type SplitGroupState,
    TabPlacement,
    type TabState,
} from "@ohm/contracts";

import { SidebarItem } from "./SidebarItem";
import type { Lift } from "./SidebarLift.svelte";
import type { SidebarProjection } from "./VisibleSidebar.svelte";

/** Derived Split View group details for one sidebar outline row. */
export interface SplitRowView {
    readonly memberTabs: readonly TabState[];
    readonly groupId: string | null;
    readonly group: SplitGroupState | null;
    readonly focusedMember: string | null;
    readonly listed: readonly TabState[];
    readonly splitMarked: boolean;
}

/** Callbacks the sidebar model exposes to a Space page view for live state checks. */
export interface SidebarPageHost {
    isMarked(item: string): boolean;
    isHeld(item: string): boolean;
    isAnnouncedSelected(item: string, isShown: boolean): boolean;
    isLifted(tabId: string): boolean;
    isGapAt(section: TabPlacement, folderId: string | null, beforeRow: string | null): boolean;
    isTabLoaded(tabId: string): boolean;
    savedTabsAriaLabel(space: SpaceState): string;
    savedTabsDescription(expanded: boolean): string;
}

/**
 * Snapshot of one Space's sidebar page (pinned tiles, header, organized/open
 * sections, and lift/selection overlays). A live page delegates selection and
 * drag queries to the sidebar model; a passing page during a Space slide draws
 * still with no selection, lift, or rename of its own.
 */
export class SidebarPageView {
    // #region Static Variables

    private static readonly emptySet: ReadonlySet<string> = new Set();

    // #endregion

    // #region Variables

    private readonly host: SidebarPageHost;

    /** The Space this page renders. */
    public readonly space: SpaceState;

    /** Tabs in `space`, indexed by tab id. */
    public readonly tabs: ReadonlyMap<string, TabState>;

    /** Folders in `space`, indexed by folder id. */
    public readonly folders: ReadonlyMap<string, FolderState>;

    /** The shown tab id in `space`, or null. */
    public readonly shownTabId: string | null;

    /** The visible sidebar outline projection for `space`. */
    public readonly rows: SidebarProjection;

    /** Whether this page is the currently active Space rather than an adjacent slide preview. */
    public readonly live: boolean;

    /** The window's card state for `space`, if any. */
    public readonly cards: ShownCards | undefined;

    /** The active sidebar drag lift when `live`, or null. */
    public readonly lift: Lift | null;

    /** The tab id being renamed inline when `live`, or null. */
    public readonly renamedTab: string | null;

    /** The folder id being renamed inline when `live`, or null. */
    public readonly renamedFolder: string | null;

    /** Tabs currently playing a refusal shake animation when `live`. */
    public readonly shaken: ReadonlySet<string>;

    /** Folders (and their descendants) currently carried by a drag lift when `live`. */
    public readonly liftedFolders: ReadonlySet<string>;

    /** Whether saved tabs under the Space header are expanded. */
    public readonly savedTabsExpanded: boolean;

    /** Pinned tabs visible in the top grid. */
    public readonly pinnedTabs: readonly TabState[];

    /** Count of unlifted pinned tabs for column balancing. */
    public readonly pinnedCount: number;

    public get pinSlotCount(): number {
        const gap = this.lift?.aim?.gap;
        return this.pinnedCount + Number(!this.lift?.refusal && gap?.section.isGrid === true);
    }

    /** Whether the pinned grid should render (has pins or an active drag). */
    public readonly showsPins: boolean;

    /** Root lists beneath the pinned grid. */
    public readonly rest: readonly SidebarList[];

    /** Whether the Clear All control is available on the current tabs divider. */
    public readonly canClearAll: boolean;

    /** Whether the Clear Others control is available on the current tabs divider. */
    public readonly canClearOthers: boolean;

    /** Whether this page renders the open utility list instead of the Space's tabs. */
    public readonly showsUtilityList: boolean;

    /** Whether this page renders its Space content blurred and inert while locked. */
    public readonly showsLocked: boolean;

    /** Whether this page renders its Space content interactively. */
    public readonly showsContent: boolean;

    /** The root lists rendered in the main scrolling tab list. */
    public readonly visibleRootLists: readonly SidebarList[];

    /** Whether a fallback current-tabs section should render when no current list exists. */
    public readonly showsFallbackCurrentSection: boolean;

    /** Accessible name of the Space header saved-tabs toggle button. */
    public get savedTabsAriaLabel(): string {
        return this.host.savedTabsAriaLabel(this.space);
    }

    /** Accessible description stating whether clicking expands or collapses saved tabs. */
    public get savedTabsDescription(): string {
        return this.host.savedTabsDescription(this.savedTabsExpanded);
    }

    // #endregion

    // #region Constructors

    /** Builds the view state for one Space page of the sidebar. */
    public constructor(
        host: SidebarPageHost,
        space: SpaceState,
        tabs: ReadonlyMap<string, TabState>,
        folders: ReadonlyMap<string, FolderState>,
        shownTabId: string | null,
        rows: SidebarProjection,
        live: boolean,
        cards: ShownCards | undefined,
        lift: Lift | null,
        renamedTab: string | null,
        renamedFolder: string | null,
        shaken: ReadonlySet<string>,
        liftedFolders: ReadonlySet<string>,
        savedTabsExpanded: boolean,
        canClearAll: boolean,
        canClearOthers: boolean,
        hasUtilitySurface: boolean,
        locked: boolean,
    ) {
        this.host = host;
        this.space = space;
        this.tabs = tabs;
        this.folders = folders;
        this.shownTabId = shownTabId;
        this.rows = rows;
        this.live = live;
        this.cards = cards;
        this.lift = lift;
        this.renamedTab = renamedTab;
        this.renamedFolder = renamedFolder;
        this.shaken = live ? shaken : SidebarPageView.emptySet;
        this.liftedFolders = live ? liftedFolders : SidebarPageView.emptySet;
        this.savedTabsExpanded = savedTabsExpanded;
        const pinned = rows.pinned?.rows ?? [];
        this.pinnedTabs = pinned.flatMap((row) => tabs.get(row.id) ?? []);
        this.pinnedCount = pinned.filter((row) => tabs.has(row.id) && !this.isLifted(row.id)).length;
        this.showsPins = pinned.length > 0 || !!lift;
        this.rest = rows.roots;
        this.canClearAll = canClearAll;
        this.canClearOthers = canClearOthers;
        this.showsUtilityList = hasUtilitySurface && live;
        this.showsLocked = !hasUtilitySurface && locked;
        this.showsContent = !hasUtilitySurface && !locked;
        this.visibleRootLists = this.rest.filter(
            (list) => list.folderId === null && (list.rows.length > 0 || !!lift || SidebarPageView.isCurrentTop(list)),
        );
        this.showsFallbackCurrentSection = !this.rest.some((list) => SidebarPageView.isCurrentTop(list));
    }

    // #endregion

    // #region Actions - Queries

    /** Whether `list` is the top-level current-tabs list. */
    public static isCurrentTop(list: SidebarList): boolean {
        return list.folderId === null && list.section === TabPlacement.current;
    }

    /** Whether `item` is marked as part of the current sidebar selection. */
    public marked(item: string): boolean {
        return this.live && this.host.isMarked(item);
    }

    /** Whether `item` is actively held in the sidebar selection. */
    public held(item: string): boolean {
        return this.live && this.host.isHeld(item);
    }

    /** Whether assistive technology hears `item` as selected; `isShown` says whether it is the shown tab. */
    public announcedSelected(item: string, isShown: boolean): boolean {
        return this.live ? this.host.isAnnouncedSelected(item, isShown) : isShown;
    }

    /** Whether `tabId` is currently carried by an active drag lift. */
    public isLifted(tabId: string): boolean {
        return this.live && this.host.isLifted(tabId);
    }

    /** Whether the drag lift currently aims at the insertion gap described by its coordinates. */
    public gapAt(section: TabPlacement, folderId: string | null, beforeRow: string | null): boolean {
        return this.live && !this.lift?.refusal && this.host.isGapAt(section, folderId, beforeRow);
    }

    /** Whether `tabId` is resident or holds a live engine page. */
    public isTabLoaded(tabId: string): boolean {
        return this.host.isTabLoaded(tabId);
    }

    /** Builds the row details for a single tab row or a Split View group row. */
    public splitRow(row: SidebarRow): SplitRowView {
        const members = row.kind.groupsTabs ? row.members : [row.id];
        const memberTabs = members.map((id) => this.tabs.get(id)).filter((tab): tab is TabState => !!tab);
        const groupId = row.kind.groupsTabs ? (memberTabs[0]?.splitGroupId ?? null) : null;
        const group = groupId ? (this.space.splitGroups.find((candidate) => candidate.id === groupId) ?? null) : null;
        const focusedMember = memberTabs.find((tab) => tab.id === this.shownTabId)?.id ?? null;
        const listed = group?.isCollapsed ? memberTabs.filter((tab) => tab.id === focusedMember) : memberTabs;
        const splitMarked = row.kind.groupsTabs && row.members.some((id) => this.marked(SidebarItem.tab(id)));
        return { memberTabs, groupId, group, focusedMember, listed, splitMarked };
    }

    // #endregion
}
