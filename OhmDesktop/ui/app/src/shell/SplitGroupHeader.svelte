<script lang="ts">
    import { untrack } from "svelte";

    import type { BrandColor, SpaceState, SplitGroupState, TabState } from "@ohm/contracts";
    import { entranceScale, motion as tokens } from "@ohm/design";

    import { Presence } from "../animation/Presence";
    import type { Session } from "../Session";
    import SymbolIcon from "../SymbolIcon.svelte";
    import DeckCard from "./DeckCard.svelte";
    import { ColorPicker, EmojiPicker, Popover } from "./pickers";
    import { TabIcon } from "./Sidebar";
    import type { SidebarMenus } from "./Sidebar/SidebarMenus";
    import { SidebarRowMotion } from "./Sidebar/SidebarRowMotion.svelte";
    import type { WindowSidebar } from "./Sidebar/WindowSidebar.svelte";
    import { SplitGroupHeaderModel } from "./SplitGroupHeaderModel.svelte";
    import SplitNameField from "./SplitNameField.svelte";

    /**
     * The Mac's BrowserSidebarSplitGroupHeader: the split's own row, standing as
     * a folder's header does, with its members' icons stacked in the folder
     * symbol's column, or a chevron while it is collapsed, and its title.
     */
    let {
        session,
        space,
        groupId,
        branch,
        group,
        members,
        focusedId,
        focusedDeck,
        pagesByTab,
        depth,
        sidebar,
        menus,
        motion,
    }: {
        session: Session;
        space: SpaceState;
        groupId: string;
        branch: string;
        group: SplitGroupState | null;
        members: readonly TabState[];
        focusedId: string | null;
        focusedDeck: readonly string[] | null;
        pagesByTab: ReadonlyMap<string, string>;
        depth: number;
        /** The sidebar the header stands in, which renames it and chooses its look. */
        sidebar: WindowSidebar;
        /** The sidebar's menus, which offer the selection's where it holds a member. */
        menus: SidebarMenus;
        /** Called just before the split opens or closes, so the rows around it can move as it does. */
        motion: SidebarRowMotion;
    } = $props();

    const model = new SplitGroupHeaderModel(
        untrack(() => session),
        untrack(() => sidebar),
        untrack(() => menus),
        untrack(() => motion),
        {
            get space() {
                return space;
            },
            get groupId() {
                return groupId;
            },
            get group() {
                return group;
            },
            get members() {
                return members;
            },
            get focusedId() {
                return focusedId;
            },
            get focusedDeck() {
                return focusedDeck;
            },
            get pagesByTab() {
                return pagesByTab;
            },
        },
    );
    const glyph = SplitGroupHeaderModel.glyphSize;
</script>

<div
    class="sidebar-row folder-row split-header"
    style={SidebarRowMotion.placement(depth, true)}
    role="treeitem"
    tabindex="-1"
    aria-owns={branch}
    aria-expanded={!model.collapsed}
    aria-label={model.title}
    data-split-group={groupId}
    {@attach sidebar.elements.mount(groupId, model.selectionItem)}
    {...{ "aria-description": model.description }}
    onclick={(event) => model.click(event)}
    onkeydown={(event) => model.keyDown(event)}
    ondblclick={() => model.doubleClick()}
    onauxclick={(event) => model.auxClick(event)}
    oncontextmenu={(event) => model.contextMenu(event)}
>
    <!-- The one going leaves the column to the one coming, in its place. -->
    <span class="split-header-icon" aria-hidden="true">
        {#each model.chevronSlots as slot (slot.key)}
            <span
                class="split-chevron"
                in:Presence.transition={{ pose: { opacity: 0, rotate: 90 }, timing: tokens.disclosure }}
                out:Presence.transition={{ pose: { opacity: 0, rotate: 90 }, timing: tokens.disclosure, pop: true }}
            >
                <SymbolIcon name="chevron.right" size={glyph * 0.75} strokeWidth={2.25} />
            </span>
        {/each}
        {#each model.emojiSlots as slot (slot.key)}
            <span
                class="split-emoji"
                style:font-size="{glyph * 0.9}px"
                transition:Presence.transition={{
                    pose: { opacity: 0, scale: entranceScale },
                    timing: tokens.disclosure,
                    pop: true,
                    reduced: { opacity: 1, scale: 1 },
                }}
            >
                {slot.emoji}
            </span>
        {/each}
        {#each model.deckSlots as slot (slot.key)}
            <span
                transition:Presence.transition={{
                    pose: { opacity: 0, scale: entranceScale },
                    timing: tokens.disclosure,
                    pop: true,
                    reduced: { opacity: 1, scale: 1 },
                }}
            >
                <span class="split-deck" style:width="{glyph * 1.45}px" style:height="{glyph}px">
                    {#each model.deckEntries as entry (entry.member.id)}
                        <DeckCard focused={entry.focused} {focusedId} size={glyph} style={entry.style}>
                            <TabIcon {session} tab={entry.member} pageId={entry.pageId} size={glyph} />
                        </DeckCard>
                    {/each}
                </span>
            </span>
        {/each}
    </span>
    {#if model.renaming}
        <SplitNameField initial={model.title} onDone={(name) => model.finishRename(name)} />
    {:else}
        <span class="row-title split-header-title">{model.title}</span>
    {/if}
    <button
        type="button"
        class="split-header-actions"
        data-roving-action
        aria-haspopup="menu"
        aria-label={model.actionsLabel}
        onclick={(event) => model.openActions(event)}
    >
        <SymbolIcon name="ellipsis" size={14} />
    </button>
    {#if model.colorAnchor}
        <Popover anchor={model.colorAnchor} label={model.colorLabel} onClose={() => model.closeLook()}>
            <ColorPicker
                title={model.colorLabel}
                color={model.tintColor}
                resetTitle={model.colorResetLabel}
                onChoose={(tint: BrandColor) => model.setTint(tint)}
                onReset={() => model.setTint(null)}
            />
        </Popover>
    {/if}
    {#if model.iconAnchor}
        <Popover anchor={model.iconAnchor} label={model.iconLabel} onClose={() => model.closeLook()}>
            <EmojiPicker
                title={model.iconLabel}
                current={model.emojiIcon}
                resetTitle={model.iconResetLabel}
                onChoose={(emoji) => model.setIcon(emoji)}
                onReset={() => model.setIcon(null)}
            />
        </Popover>
    {/if}
</div>
