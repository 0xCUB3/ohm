import {
    type BrandColor,
    CollapseSplit,
    SidebarChromeLabel,
    type SpaceState,
    type SplitGroupState,
    SplitGroupStateTexts,
    type TabState,
} from "@ohm/contracts";

import { SpecialKey } from "../core/SpecialKey";
import type { Session } from "../Session";
import { FolderColorPalette } from "./pickers/FolderColorPalette";
import { SidebarItem } from "./Sidebar/SidebarItem";
import type { SidebarMenus } from "./Sidebar/SidebarMenus";
import type { SidebarRowMotion } from "./Sidebar/SidebarRowMotion.svelte";
import type { WindowSidebar } from "./Sidebar/WindowSidebar.svelte";

/** Reactive properties supplied to a Split View sidebar header. */
export interface SplitGroupHeaderSource {
    readonly space: SpaceState;
    readonly groupId: string;
    readonly group: SplitGroupState | null;
    readonly members: readonly TabState[];
    readonly focusedId: string | null;
    readonly focusedDeck: readonly string[] | null;
    readonly pagesByTab: ReadonlyMap<string, string>;
}

/** One member card positioned inside the Split View header's stacked deck. */
export interface SplitDeckEntry {
    readonly member: TabState;
    readonly pageId: string | null;
    readonly focused: boolean;
    readonly style: {
        readonly scale: number;
        readonly rotate: number;
        readonly x: number;
        readonly y: number;
        readonly zIndex: number;
    };
}

interface KeyedSlot {
    readonly key: string;
}

interface EmojiSlot {
    readonly key: string;
    readonly emoji: string;
}

/**
 * Presentation and interaction model for a Split View's sidebar header row,
 * matching the Mac's `BrowserSidebarSplitGroupHeader` and
 * `BrowserSidebarSplitGroupRowMetrics`.
 */
export class SplitGroupHeaderModel {
    // #region Static Variables

    /** The icon glyph size in CSS pixels, matching `BrowserSidebarSplitGroupRowMetrics`. */
    public static readonly glyphSize = 18;

    private static readonly empty: readonly never[] = [];
    private static readonly chevronShown: readonly KeyedSlot[] = [{ key: "chevron" }];
    private static readonly deckShown: readonly KeyedSlot[] = [{ key: "deck" }];

    // #endregion

    // #region Variables

    private readonly session: Session;
    private readonly sidebar: WindowSidebar;
    private readonly menus: SidebarMenus;
    private readonly motion: SidebarRowMotion;
    private readonly source: SplitGroupHeaderSource;

    /** The Split View's display title, falling back to the core's default title. */
    public get title(): string {
        return this.source.group?.displayTitle ?? SplitGroupStateTexts.defaultTitle.text;
    }

    /**
     * The selection item the header stands for: its first member, which the
     * sidebar's selection addresses, where the header itself is no item of it.
     */
    public get selectionItem(): string {
        const [first] = this.source.members;
        return first ? SidebarItem.tab(first.id) : this.source.groupId;
    }

    /** Whether the Split View's member rows are currently collapsed. */
    public get collapsed(): boolean {
        return this.source.group?.isCollapsed ?? false;
    }

    /** Whether this Split View's title is currently being edited inline. */
    public get renaming(): boolean {
        return this.sidebar.renamedSplit === this.source.groupId;
    }

    /** The anchor rectangle for the Split View color picker popover, if open. */
    public get colorAnchor(): DOMRect | null {
        return this.sidebar.splitColorAnchor(this.source.groupId);
    }

    /** The anchor rectangle for the Split View emoji picker popover, if open. */
    public get iconAnchor(): DOMRect | null {
        return this.sidebar.splitIconAnchor(this.source.groupId);
    }

    /** The accessible description stating whether activating the row expands or collapses it. */
    public get description(): string {
        return this.collapsed ? SidebarChromeLabel.expandsSplitView.text : SidebarChromeLabel.collapsesSplitView.text;
    }

    /** The accessible label and tooltip for the trailing Split View actions button. */
    public get actionsLabel(): string {
        return SidebarChromeLabel.splitViewActions.text;
    }

    /** The title and accessible label for the Split View color picker. */
    public get colorLabel(): string {
        return SidebarChromeLabel.splitViewColor.text;
    }

    /** The reset button title for the color picker when a custom tint is set. */
    public get colorResetLabel(): string | null {
        return this.source.group?.tint ? SidebarChromeLabel.useDefaultColor.text : null;
    }

    /** The currently chosen tint or the default folder tint. */
    public get tintColor(): BrandColor {
        return this.source.group?.tint ?? FolderColorPalette.folderDefault;
    }

    /** The title and accessible label for the Split View icon picker. */
    public get iconLabel(): string {
        return SidebarChromeLabel.splitViewIcon.text;
    }

    /** The reset button title for the icon picker when a custom emoji is set. */
    public get iconResetLabel(): string | null {
        return this.source.group?.displayEmojiIcon ? SidebarChromeLabel.useStackedIcons.text : null;
    }

    /** The custom emoji currently assigned to this Split View, or null. */
    public get emojiIcon(): string | null {
        return this.source.group?.displayEmojiIcon ?? null;
    }

    /** The single-element list rendered when the collapsed chevron should be shown. */
    public get chevronSlots(): readonly KeyedSlot[] {
        return this.collapsed ? SplitGroupHeaderModel.chevronShown : SplitGroupHeaderModel.empty;
    }

    /** The single-element list rendered when the Split View's custom emoji should be shown. */
    public get emojiSlots(): readonly EmojiSlot[] {
        if (this.collapsed) return SplitGroupHeaderModel.empty;
        const emoji = this.source.group?.displayEmojiIcon;
        return emoji ? [{ key: "emoji", emoji }] : SplitGroupHeaderModel.empty;
    }

    /** The single-element list rendered when the stacked member deck should be shown. */
    public get deckSlots(): readonly KeyedSlot[] {
        return !this.collapsed && !this.source.group?.displayEmojiIcon
            ? SplitGroupHeaderModel.deckShown
            : SplitGroupHeaderModel.empty;
    }

    /**
     * The members' icons stacked like cards, at most three, the focused one last
     * and on top: each further back is a little smaller, turned a little about
     * its foot, and lifted a little.
     */
    public get deckEntries(): readonly SplitDeckEntry[] {
        const memberById = new Map(this.source.members.map((member) => [member.id, member]));
        const deck =
            this.source.focusedDeck?.flatMap((id) => memberById.get(id) ?? []) ?? this.source.members.slice(0, 3);
        const front = Math.max(deck.length - 1, 0);
        const glyph = SplitGroupHeaderModel.glyphSize;
        return deck.map((member, index) => ({
            member,
            pageId: this.source.pagesByTab.get(member.id) ?? null,
            focused: member.id === this.source.focusedId,
            style: {
                scale: 1 - (front - index) * 0.055,
                rotate: (index - front) * 3.5,
                x: index * glyph * 0.28,
                y: (front - index) * glyph * 0.045,
                zIndex: index,
            },
        }));
    }

    // #endregion

    // #region Constructors

    /** Creates the header model for one Split View row in the sidebar. */
    public constructor(
        session: Session,
        sidebar: WindowSidebar,
        menus: SidebarMenus,
        motion: SidebarRowMotion,
        source: SplitGroupHeaderSource,
    ) {
        this.session = session;
        this.sidebar = sidebar;
        this.menus = menus;
        this.motion = motion;
        this.source = source;
    }

    // #endregion

    // #region Actions - Interaction

    /** Toggles the collapsed state on single click when not renaming. */
    public click(event: MouseEvent): void {
        if (this.renaming || event.detail > 1) return;
        this.toggle();
    }

    /** Toggles the collapsed state on Return or Space when the row itself is focused. */
    public keyDown(event: KeyboardEvent): void {
        if (this.renaming || event.target !== event.currentTarget) return;
        if (!SpecialKey.returnKey.matches(event) && !SpecialKey.space.matches(event)) return;
        event.preventDefault();
        this.toggle();
    }

    /** Begins inline renaming on double click. */
    public doubleClick(): void {
        this.sidebar.renameSplitGroup(this.source.space.id, this.source.groupId);
    }

    /** Handles middle click to close the Split View. */
    public auxClick(event: MouseEvent): void {
        this.menus.closeSplit(event, this.source.space.id, this.source.groupId);
    }

    /** Opens the Split View context menu. */
    public contextMenu(event: MouseEvent): void {
        this.menus.splitGroup(event, this.source.space.id, this.source.groupId, this.source.members[0]?.id ?? "");
    }

    /** Opens the Split View actions menu from the trailing ellipsis button. */
    public openActions(event: MouseEvent & { currentTarget: HTMLButtonElement }): void {
        event.stopPropagation();
        this.menus.splitGroupActions(
            event.currentTarget,
            this.source.space.id,
            this.source.groupId,
            this.source.members[0]?.id ?? "",
        );
    }

    /** Commits or cancels the inline rename. */
    public finishRename(name: string | null): void {
        this.sidebar.finishSplitRename(name);
    }

    /** Closes any open color or icon picker for the Split View. */
    public closeLook(): void {
        this.sidebar.closeSplitLook();
    }

    /** Applies or resets the Split View's tint color. */
    public setTint(tint: BrandColor | null): void {
        this.sidebar.tintSplit(this.source.groupId, tint);
    }

    /** Applies or resets the Split View's custom emoji icon. */
    public setIcon(emoji: string | null): void {
        this.sidebar.setSplitIcon(this.source.groupId, emoji);
    }

    private toggle(): void {
        this.motion.prepare();
        void this.session.core
            .send(
                CollapseSplit({
                    workspaceId: this.session.workspaceId,
                    spaceId: this.source.space.id,
                    groupId: this.source.groupId,
                    isCollapsed: !this.collapsed,
                }),
            )
            .catch(() => {});
    }

    // #endregion
}
