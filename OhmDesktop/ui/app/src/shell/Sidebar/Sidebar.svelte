<script lang="ts" module>
    import type { PageState, SpaceState } from "@ohm/contracts";

    import type { Browsing } from "../../core/Browsing";
    import type { Downloads } from "../../Downloads.svelte";
    import type { Session } from "../../Session";
    import type { TabPictures } from "../../switcher/TabPictures";
    import type { UtilityPresentation as WindowUtilities } from "../../utilities/UtilityPresentation.svelte";
    import type { SidebarMenus as WindowSidebarMenus } from "./SidebarMenus";
    import type { PracticeSidebar, WindowSidebar } from "./WindowSidebar.svelte";

    interface SidebarProps {
        readonly previews?: { pictures: TabPictures; enabled: boolean };
        readonly session: Session;
        readonly browsing: Browsing;
        readonly space: SpaceState;
        readonly spaces: readonly SpaceState[];
        readonly shownTabId: string | null;
        /** The tab the window shows in each Space, which a Space's page marks as a slide shows it. */
        readonly shownTabs: ReadonlyMap<string, string>;
        readonly page: PageState | null;
        /** Each tab's live page in this window, by tab. */
        readonly pagesByTab: ReadonlyMap<string, string>;
        /** Whether the navigation buttons head the sidebar, as on the Mac, rather than the window's title bar. */
        readonly showsNavigation: boolean;
        readonly addressInSidebar?: boolean;
        /** The window's downloads, inside Ohm's own window; none in development. */
        readonly downloads: Downloads | null;
        /** The window's sidebar as the rest of the window reaches it, or the practice window's own. */
        readonly windowSidebar: WindowSidebar;
        /** The sidebar's menus, which the core answers, under the window the sidebar stands in. */
        readonly sidebarMenus: WindowSidebarMenus;
        /** The window's utility lists; the practice's sidebar opens none. */
        readonly utilityPresentation?: WindowUtilities;
        /** Whether the sidebar is docked beside the page rather than floating over it. */
        readonly docked: boolean;
        /** Floats a docked sidebar over the page, or docks a floating one. */
        readonly onToggleDock: () => void;
        /** The Getting Started practice this sidebar serves, if it is the practice's rather than the window's. */
        readonly practice?: PracticeSidebar;
    }
</script>

<script lang="ts">
    import { untrack } from "svelte";

    import { MenuLabel, SidebarChromeLabel, type SidebarList, TabPlacement } from "@ohm/contracts";

    import { BrandColorStyle } from "../../appearance/BrandColorStyle";
    import { Portal } from "../../Portal";
    import { SpaceIdentityIcon } from "../../spaces/SpaceIdentity";
    import SpacePageStrip from "../../spaces/SpacePageStrip.svelte";
    import SpaceSwitcher from "../../spaces/SpaceSwitcher.svelte";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { CommonListsButton, UtilityFan } from "../../utilities/CommonLists";
    import UtilityList from "../../utilities/UtilityList.svelte";
    import { ChromeBarTransition } from "../ChromeBarTransition";
    import ChromeButton from "../ChromeButton.svelte";
    import { ChromeButtonPress } from "../ChromeButtonPress";
    import { PinnedExtensionStrip } from "../ExtensionActions";
    import NavigationButtons from "../NavigationButtons.svelte";
    import { ColorPicker, EmojiPicker, Popover } from "../pickers";
    import { PreviewState } from "../PreviewState.svelte";
    import { RovingFocus } from "../RovingFocus";
    import SidebarScrollAffordance from "../SidebarScrollAffordance.svelte";
    import { SidebarScrollAffordanceModel } from "../SidebarScrollAffordanceModel.svelte";
    import SidebarWidgets from "../SidebarWidgets/SidebarWidgets.svelte";
    import SplitGroupHeader from "../SplitGroupHeader.svelte";
    import TabPreviewLayer from "../TabPreview.svelte";
    import CurrentTabsDivider from "./CurrentTabsDivider.svelte";
    import FolderRow from "./FolderRow.svelte";
    import LiftPreview from "./LiftPreview.svelte";
    import PageAddress from "./PageAddress.svelte";
    import PinnedGrid from "./PinnedGrid.svelte";
    import PinnedTileFace from "./PinnedTileFace.svelte";
    import { SidebarItem } from "./SidebarItem";
    import { SidebarModel } from "./SidebarModel.svelte";
    import { SidebarPageView } from "./SidebarPageView";
    import { SidebarRowMotion } from "./SidebarRowMotion.svelte";
    import TabRow from "./TabRow.svelte";

    /**
     * The window's sidebar: navigation, the address field, the Space's pinned
     * tiles, its organized and open tabs, and the Space switcher. Rows come from
     * the core's sidebar outline, which already orders and nests them.
     */
    let {
        session,
        browsing,
        space,
        spaces,
        shownTabId,
        shownTabs,
        page,
        pagesByTab,
        addressInSidebar = true,
        showsNavigation,
        downloads,
        windowSidebar,
        sidebarMenus,
        utilityPresentation,
        docked,
        onToggleDock,
        practice,
        previews,
    }: SidebarProps = $props();

    const outlineId = $props.id();
    const scrollPositions = new Map<string, number>();
    const model = new SidebarModel(
        untrack(() => session),
        untrack(() => windowSidebar),
        untrack(() => sidebarMenus),
        untrack(() => utilityPresentation),
        {
            get space() {
                return space;
            },
            get spaces() {
                return spaces;
            },
            get shownTabId() {
                return shownTabId;
            },
            get shownTabs() {
                return shownTabs;
            },
            get page() {
                return page;
            },
            get pagesByTab() {
                return pagesByTab;
            },
            get docked() {
                return docked;
            },
            get practice() {
                return practice;
            },
            get previewsEnabled() {
                return previews?.enabled ?? false;
            },
        },
    );
</script>

<!-- One Space's page of the sidebar, as the Mac's BrowserSidebarSpacePage: its pins, its header and its tabs. -->
{#snippet renderPage(pageSpace: SpaceState, isLive: boolean)}
    {@const pageSpaceId = pageSpace.id}
    {@const view = model.pageView(pageSpace, isLive)}
    {#snippet newTabRow()}
        <button class="sidebar-row new-tab-row" onclick={() => model.openNewTab()}>
            <span class="row-glyph"><SymbolIcon name="plus" /></span>
            <span class="row-title">{model.newTabLabel}</span>
        </button>
    {/snippet}
    {#snippet clearLine()}
        <CurrentTabsDivider
            modifiers={model.owner.modifiers}
            canClearAll={view.canClearAll}
            canClearOthers={view.canClearOthers}
            sidebar={model.owner}
            spaceId={pageSpace.id}
        />
    {/snippet}
    {#snippet renderList(list: SidebarList, branch?: string)}
        {@const current = SidebarPageView.isCurrentTop(list)}
        <section
            class={`tab-section${SidebarPageView.isCurrentTop(list) ? " current-tabs" : ""}${list.folderId && view.liftedFolders.has(list.folderId) ? " lifted" : ""}${view.gapAt(list.section, list.folderId, null) ? " drop-at-end" : ""}`}
            data-list-section={list.section.name}
            data-list-folder={list.folderId ?? ""}
        >
            {#if SidebarPageView.isCurrentTop(list)}
                {@render clearLine()}
                {@render newTabRow()}
            {/if}
            <div
                class="sidebar-outline"
                role={branch ? "group" : "tree"}
                id={branch}
                data-branch={branch}
                aria-label={branch ? undefined : current ? MenuLabel.currentTabs.text : MenuLabel.savedTabs.text}
                aria-multiselectable={branch ? undefined : true}
                {@attach branch ? undefined : RovingFocus.tree.attach()}
            >
                {#each list.rows as row (row.id)}
                    {@const insertsBefore = view.gapAt(list.section, list.folderId, row.id)}
                    {#if row.kind.opensList}
                        {@const folder = view.folders.get(row.id)}
                        {#if folder}
                            {@const renamesFolder = view.renamedFolder === folder.id}
                            {@const inside = view.rows.insides.get(folder.id)}
                            {@const branch = inside && outlineId + "-folder-" + folder.id}
                            <div
                                class={["folder-section", folder.isGroup && "group"]}
                                style={SidebarRowMotion.sectionPlacement(row.depth)}
                                style:--folder-tint={BrandColorStyle.css(folder.displayColor)}
                            >
                                <FolderRow
                                    {folder}
                                    {branch}
                                    tabCount={view.rows.folderCounts.get(folder.id) ?? 0}
                                    hasTabsToClose={model.folderHasTabsToClose(view, folder)}
                                    expanded={view.rows.expanded.has(folder.id)}
                                    elements={model.owner.elements}
                                    depth={row.depth}
                                    renaming={renamesFolder}
                                    marked={view.marked(SidebarItem.folder(folder.id))}
                                    held={view.held(SidebarItem.folder(folder.id))}
                                    lifted={view.liftedFolders.has(folder.id)}
                                    {insertsBefore}
                                    aimedInto={view.lift?.aim?.folderId === folder.id}
                                    onPress={(event) => model.pressFolder(folder.id, renamesFolder, event)}
                                    onToggle={(event) => model.toggleFolder(folder, event)}
                                    onCloseTabs={() => model.closeFolderTabs(view, folder)}
                                    onOpenActions={(anchor) =>
                                        model.menus.folderActions(anchor, pageSpaceId, folder.id)}
                                    onContextMenu={(event) => model.folderContextMenu(folder.id, event)}
                                    onRenamed={(title) => model.owner.finishRename(title)}
                                />
                                {#if inside}
                                    {@render renderList(inside, branch)}
                                {/if}
                            </div>
                        {/if}
                    {:else}
                        {@const split = view.splitRow(row)}
                        {#snippet tabRows()}
                            {#each split.listed as tab (tab.id)}
                                {@const renamesTab = view.renamedTab === tab.id}
                                <TabRow
                                    {session}
                                    sidebar={view.live ? model : undefined}
                                    {tab}
                                    pageId={pagesByTab.get(tab.id) ?? null}
                                    resident={model.residesWithoutPage(tab.id)}
                                    depth={row.kind.groupsTabs ? row.depth + 1 : row.depth}
                                    inSplit={row.kind.groupsTabs}
                                    selected={tab.id === view.shownTabId}
                                    renaming={renamesTab}
                                    row={row.kind.groupsTabs
                                        ? null
                                        : {
                                              id: row.id,
                                              aroundTab:
                                                  list.section === TabPlacement.current && list.folderId === null,
                                          }}
                                    marked={!row.kind.groupsTabs && view.marked(SidebarItem.tab(tab.id))}
                                    held={view.held(SidebarItem.tab(tab.id))}
                                    announcedSelected={view.announcedSelected(
                                        SidebarItem.tab(tab.id),
                                        tab.id === view.shownTabId,
                                    )}
                                    lifted={view.isLifted(tab.id)}
                                    elements={model.owner.elements}
                                    insertsBefore={insertsBefore && !row.kind.groupsTabs}
                                    aimedAround={view.lift?.aim?.tabId === tab.id}
                                    canActivate={(event) => model.activatesRow(event)}
                                    onPress={(event) => model.pressTab(tab.id, renamesTab, event)}
                                    onSelect={(event) => model.activateTab(tab.id, event)}
                                    onContextMenu={(event) => model.tabContextMenu(tab.id, event)}
                                    onRenamed={(title) => model.owner.finishRename(title)}
                                />
                            {/each}
                        {/snippet}
                        {#if row.kind.groupsTabs}
                            {@const branch = outlineId + "-split-" + row.id}
                            <div
                                class={`split-card${split.splitMarked ? " unit-selected" : ""}${insertsBefore ? " drop-before" : ""}`}
                                data-row={row.id}
                                data-before-tab={row.members[0]}
                            >
                                {#if split.groupId}
                                    <!-- Where the window's selection holds a member, the menu is the selection's. -->
                                    <SplitGroupHeader
                                        {session}
                                        space={pageSpace}
                                        groupId={split.groupId}
                                        {branch}
                                        group={split.group}
                                        members={split.memberTabs}
                                        focusedId={split.focusedMember}
                                        focusedDeck={view.cards?.splitGroupId === split.groupId
                                            ? view.cards.focusedDeck
                                            : null}
                                        {pagesByTab}
                                        depth={row.depth}
                                        sidebar={model.owner}
                                        menus={model.menus}
                                        motion={model.input.motion}
                                    />
                                {/if}
                                <div class="sidebar-outline" role="group" id={branch} data-branch={branch}>
                                    {@render tabRows()}
                                </div>
                            </div>
                        {:else}
                            {@render tabRows()}
                        {/if}
                    {/if}
                {/each}
            </div>
        </section>
    {/snippet}
    {#snippet content()}
        <div class="sidebar-pinned-band">
            {#if !practice}
                <PinnedExtensionStrip
                    {session}
                    menus={model.menus.presenter}
                    space={pageSpace}
                    pageId={page?.id ?? null}
                    pageKey={model.extensionPageKey}
                    live={view.live}
                />
            {/if}
            {#if view.showsPins}
                <PinnedGrid
                    appearance={session.appearance}
                    className="pinned-grid"
                    count={view.pinSlotCount}
                    data-list-section={TabPlacement.pinned.name}
                    data-list-folder=""
                >
                    {#each view.pinnedTabs as tab (tab.id)}
                        {#if view.gapAt(TabPlacement.pinned, null, tab.id)}
                            <div
                                class="pin-gap"
                                aria-hidden="true"
                                {@attach (element) => model.input.drag.measurePinGap(element)}
                            ></div>
                        {/if}
                        {@const pageId = pagesByTab.get(tab.id) ?? null}
                        {@const loaded = view.isTabLoaded(tab.id)}
                        <!-- The card says what the tile is, where the person keeps previews. -->
                        <div
                            role="option"
                            tabindex="-1"
                            class={`pinned-tile${tab.id === view.shownTabId ? " selected" : ""}${loaded ? "" : " unloaded"}${view.marked(SidebarItem.tab(tab.id)) ? " unit-selected" : ""}${view.shaken.has(tab.id) ? " shaken" : ""}${view.isLifted(tab.id) ? " lifted" : ""}`}
                            data-row={tab.id}
                            data-motion-tab={tab.id}
                            data-before-tab={tab.id}
                            {@attach model.owner.elements.mount(SidebarItem.tab(tab.id))}
                            aria-label={tab.displayTitle}
                            aria-busy={model.tabLoading(pageId) || undefined}
                            {...{ "aria-description": model.pinnedDescription(loaded, pageId) }}
                            aria-current={tab.id === view.shownTabId ? "page" : undefined}
                            aria-selected={view.announcedSelected(SidebarItem.tab(tab.id), tab.id === view.shownTabId)}
                            onkeydown={(event) => model.pressPinnedKey(event)}
                            onpointerdown={(event) => model.input.press(SidebarItem.tab(tab.id), event)}
                            onclick={(event) => model.activateTab(tab.id, event)}
                            ondblclick={(event) => model.returnToSavedLocation(tab.id, event)}
                            onauxclick={(event) => model.pinnedAuxClick(tab, event)}
                            oncontextmenu={(event) => model.tabContextMenu(tab.id, event)}
                            {...PreviewState.shared.rowEvents(tab.id)}
                            title={view.showsLocked ? undefined : model.tileTitle(tab)}
                        >
                            <PinnedTileFace {session} {tab} {pageId} />
                        </div>
                    {/each}
                    {#if view.gapAt(TabPlacement.pinned, null, null)}
                        <div
                            class="pin-gap"
                            aria-hidden="true"
                            {@attach (element) => model.input.drag.measurePinGap(element)}
                        ></div>
                    {/if}
                </PinnedGrid>
            {/if}
        </div>

        <!-- The practice names its saved tabs under a caption, where the window's sidebar has the Space's header. -->
        {#if practice}
            <p class="practice-saved-caption">{model.savedCaption}</p>
        {:else}
            <div class={`space-header${view.showsPins ? "" : " without-pins"}`}>
                <button
                    class="space-header-title"
                    onclick={() => model.toggleSavedTabs(pageSpace)}
                    aria-label={view.savedTabsAriaLabel}
                    aria-expanded={view.savedTabsExpanded}
                    {...{ "aria-description": view.savedTabsDescription }}
                    {@attach ChromeButtonPress.surface}
                >
                    <!-- The ohm and the chevron share one slot, so the title never shifts as the saved tabs open. -->
                    <span
                        class={`space-header-identity${view.savedTabsExpanded ? "" : " collapsed"}`}
                        aria-hidden="true"
                    >
                        <span class="space-header-ohm">
                            <SpaceIdentityIcon
                                symbol={pageSpace.settings.symbol}
                                branding={pageSpace.settings.look}
                                paint={pageSpace.settings.paint}
                                size={20}
                            />
                        </span>
                        <span class="space-header-chevron">
                            <SymbolIcon name="chevron.right" size={9} strokeWidth={3} />
                        </span>
                    </span>
                    <span class="space-name">{pageSpace.settings.name}</span>
                    {#if pageSpace.settings.requiresAuthentication}
                        <span class="space-header-lock" aria-label={model.privateSpaceLabel}>
                            <SymbolIcon name="lock.fill" size={10} strokeWidth={3} />
                        </span>
                    {/if}
                </button>
                <ChromeButton
                    symbol="ellipsis"
                    label={model.spaceActionsLabel}
                    hasPopup="menu"
                    className="space-header-actions"
                    onClick={(button) => model.menus.spaceActions(button, space.id)}
                />
            </div>
        {/if}

        <!-- The list scrolls natively and offers Show more tabs when it comes to rest. -->
        <div class="tab-list-scroll">
            <!-- The empty area offers the Space's own actions, and a double click opens a new tab, as on the Mac. -->
            <!-- svelte-ignore a11y_no_static_element_interactions -->
            <div
                class="tab-list"
                {@attach SidebarScrollAffordanceModel.remember(scrollPositions, pageSpaceId)}
                oncontextmenu={(event) => model.backgroundContextMenu(event)}
                ondblclick={(event) => model.doubleClickBackground(event)}
            >
                <!-- The current tabs always stand under the divider, the New Tab row at their top, as on the Mac. -->
                {#each view.visibleRootLists as list (`${list.section.name}-${list.folderId ?? "root"}`)}
                    {@render renderList(list)}
                {/each}
                {#if view.showsFallbackCurrentSection}
                    <section class="tab-section current-tabs">{@render clearLine()}{@render newTabRow()}</section>
                {/if}
            </div>
            {#if isLive}
                <SidebarScrollAffordance dragging={!!view.lift} />
            {/if}
        </div>
    {/snippet}
    <!-- An open utility list takes the shown Space's page: its pins, its header
       and its tabs. Another Space's page a slide passes shows nothing. -->
    {#if view.showsUtilityList && model.utilities}
        <UtilityList
            {session}
            presentation={model.utilities}
            space={pageSpace}
            {downloads}
            menus={model.menus.presenter}
        />
    {/if}
    {#if view.showsLocked}
        <!-- A locked Space's page shows blurred and redacted, and takes nothing, as the Mac's. -->
        <div class="space-page-locked" inert aria-hidden="true" data-testid="space-page-locked">
            {@render content()}
        </div>
    {/if}
    {#if view.showsContent}
        {@render content()}
    {/if}
{/snippet}

<aside
    bind:this={model.owner.element}
    aria-label={SidebarChromeLabel.tabs.text}
    tabindex="-1"
    class={`sidebar${practice ? " practice-sidebar" : ""}`}
    style:--sidebar-corner-radius="{session.appearance.current.cornerRadius}px"
    style:--sidebar-drop-room={model.lift && `${model.lift.room}px`}
>
    {#if practice}
        <!-- The practice has one Space, and no Space strip to slide. -->
        <div class="space-pages"><div class="space-page">{@render renderPage(space, true)}</div></div>
    {/if}
    {#if !practice && showsNavigation}
        <div class="sidebar-toolbar" transition:ChromeBarTransition.sidebar={session.appearance.current.sidebarOnRight}>
            <span class="window-drag"></span>
            <NavigationButtons {browsing} menus={model.menus.presenter} windowId={session.windowId} {page} />
        </div>
    {/if}
    {#if !practice && addressInSidebar && !model.utilities?.surface}
        <div class="address-area" transition:ChromeBarTransition.sidebar={session.appearance.current.sidebarOnRight}>
            <PageAddress {session} menus={model.menus.presenter} {browsing} {space} {page} tab={model.shownTab} />
        </div>
    {/if}

    {#if !practice}
        <SpacePageStrip
            {spaces}
            liveId={space.id}
            paints={session.paints}
            gestureArea={model.owner.element}
            render={renderPage}
        />
    {/if}

    {#if model.utilities}
        {@const utilities = model.utilities}
        <SidebarWidgets {session} />
        <SpaceSwitcher
            {spaces}
            selectedId={space.id}
            appearance={session.appearance}
            paints={session.paints}
            onSelect={(spaceId) => model.selectSpace(spaceId)}
            onReorder={(spaceIds) => model.reorderSpaces(spaceIds)}
            onOhmMenu={(spaceId, event) => model.spaceOhmContextMenu(spaceId, event)}
        >
            {#snippet leading()}
                <ChromeButton symbol={model.dockButtonSymbol} label={model.dockButtonLabel} onClick={onToggleDock} />
            {/snippet}
            {#snippet trailing()}
                <CommonListsButton presentation={utilities} menus={model.menus.presenter} />
            {/snippet}
        </SpaceSwitcher>
    {/if}
    <!-- Over the page beside the sidebar, in the window's colours, whatever moves the sidebar's card. -->
    {#if model.utilities && model.windowElement}
        <div style:display="contents" {@attach Portal.to(() => model.windowElement)}>
            <UtilityFan presentation={model.utilities} />
        </div>
    {/if}
    {#if model.owner.folderLook?.choosesColor && model.lookedFolder}
        <Popover
            anchor={model.owner.folderLook.anchor}
            label={model.folderColorLabel}
            onClose={() => model.owner.closeFolderLook()}
        >
            <ColorPicker
                title={model.folderColorLabel}
                color={model.lookedFolder.displayColor}
                resetTitle={null}
                onChoose={(color) => model.chooseFolderColor(color)}
                onReset={() => model.owner.closeFolderLook()}
            />
        </Popover>
    {/if}
    {#if model.owner.folderLook && !model.owner.folderLook.choosesColor && model.lookedFolder}
        <Popover
            anchor={model.owner.folderLook.anchor}
            label={model.folderIconLabel}
            onClose={() => model.owner.closeFolderLook()}
        >
            <EmojiPicker
                title={model.folderIconLabel}
                current={model.lookedFolderEmoji}
                resetTitle={model.folderIconResetLabel}
                onChoose={(emoji) => model.chooseFolderEmoji(emoji)}
                onReset={() => model.resetFolderIcon()}
            />
        </Popover>
    {/if}
    {#if model.owner.tabLook && model.lookedTab}
        <!-- The Mac's BrowserIconCustomizationPresentation for a tab. -->
        <Popover
            anchor={model.owner.tabLook.anchor}
            label={model.tabIconLabel}
            onClose={() => model.owner.closeTabLook()}
        >
            <EmojiPicker
                title={model.tabIconLabel}
                current={model.lookedTabEmoji}
                resetTitle={model.tabIconResetLabel}
                onChoose={(emoji) => model.chooseTabEmoji(emoji)}
                onReset={() => model.resetTabIcon()}
            />
        </Popover>
    {/if}
    {#if model.lift}
        <LiftPreview
            {session}
            drag={model.input.drag}
            lift={model.lift}
            tab={model.liftedTab}
            folder={model.liftedFolder}
            pageId={model.liftedPageId}
        />
    {/if}
</aside>

{#if previews}
    <TabPreviewLayer
        {session}
        {space}
        tabs={model.tabs}
        {shownTabId}
        folderMembers={model.projection.folderMembers}
        {pagesByTab}
        pictures={previews.pictures}
        enabled={model.previewsActive}
        onSelect={(id) => model.selectPreviewTab(id)}
    >
        {#snippet folderRow(tab, inner)}
            <TabRow
                {session}
                sidebar={model}
                {tab}
                preview={inner}
                pageId={pagesByTab.get(tab.id) ?? null}
                resident={model.residesWithoutPage(tab.id)}
                depth={0}
                inSplit={false}
                selected={tab.id === shownTabId}
                renaming={false}
                row={null}
                marked={false}
                held={false}
                announcedSelected={tab.id === shownTabId}
                lifted={false}
                insertsBefore={false}
                aimedAround={false}
                onPress={(event) => model.pressPreviewRow(tab.id, event)}
                canActivate={(event) => model.activatesRow(event)}
                onSelect={(event) => model.activatePreviewRow(tab.id, event)}
                onContextMenu={(event) => model.previewRowContextMenu(tab.id, event)}
                onRenamed={(title) => model.owner.finishRename(title)}
            />
        {/snippet}
    </TabPreviewLayer>
{/if}

<style>
    .sidebar-pinned-band {
        display: flex;
        flex: none;
        flex-direction: column;
        gap: var(--ohm-space-small);
        margin-inline: calc(-1 * var(--ohm-space-small));
        padding-inline: var(--ohm-space-small);
    }

    .sidebar-pinned-band:empty {
        display: none;
    }
</style>
