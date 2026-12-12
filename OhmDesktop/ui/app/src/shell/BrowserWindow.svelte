<script lang="ts">
    import { untrack } from "svelte";

    import { type PageState, type SpaceState } from "@ohm/contracts";

    import { CommandPalette } from "../palette/CommandPalette";
    import ArtworkCreditsSheet from "../spaces/ArtworkCreditsSheet.svelte";
    import SpaceAccessView from "../spaces/SpaceAccessView.svelte";
    import { SpaceContentStrip } from "../spaces/SpaceContentStrip";
    import RecentTabSwitcher from "../switcher/RecentTabSwitcher.svelte";
    import AppMenuButton from "./AppMenuButton.svelte";
    import { BrowserWindowModel, type BrowserWindowSource } from "./BrowserWindowModel.svelte";
    import { ChromeBarTransition } from "./ChromeBarTransition";
    import ChromeButton from "./ChromeButton.svelte";
    import DownloadFlights from "./DownloadFlights.svelte";
    import FullscreenDisclosure from "./FullscreenDisclosure.svelte";
    import NavigationButtons from "./NavigationButtons.svelte";
    import Notices from "./Notices.svelte";
    import PageColumns, { type ColumnCard } from "./PageColumns.svelte";
    import PeekLayer from "./PeekLayer.svelte";
    import ExtensionReviewLayer from "./prompts/ExtensionReview.svelte";
    import QuestionSheets from "./questions/QuestionSheets.svelte";
    import ShareSourcePicker from "./ScreenSharing/ShareSourcePicker.svelte";
    import { Sidebar } from "./Sidebar";
    import PageAddress from "./Sidebar/PageAddress.svelte";
    import SidebarDialogLayer from "./SidebarDialogs.svelte";
    import SidebarSlot from "./SidebarSlot.svelte";
    import { SidebarSlotModel } from "./SidebarSlotModel.svelte";
    import { SpaceBanner } from "./SpaceBanner";
    import SpaceCard from "./SpaceCard.svelte";
    import TitleBar from "./TitleBar.svelte";

    const props: BrowserWindowSource = $props();
    const model = untrack(() => new BrowserWindowModel(props));
    const {
        projection,
        layout,
        focus,
        downloads,
        windowSidebar,
        sidebarMenus,
        utilities,
        palette,
        windowPeek,
        pictures,
        recentTabs,
        spaceQuestions,
        windowQuestions,
        menus: windowMenus,
        layers,
    } = model;
</script>

<svelte:window onkeydowncapture={(event) => model.captureKey(event)} />

{#snippet pageBar(
    barSpace: SpaceState,
    barTab: string | null,
    barPage: PageState | null,
    focused: boolean,
    leading: boolean,
)}
    {@const session = model.session}
    {@const browsing = model.browsing}
    {#if layout.showsDockButton(leading)}
        <ChromeButton
            symbol={layout.dockSymbol}
            label={layout.dockLabel}
            className="page-bar-dock"
            onClick={() => layout.toggleDock()}
        />
    {/if}
    <NavigationButtons {browsing} menus={windowMenus} windowId={session.windowId} page={barPage} />
    <div class="page-address-host address-area">
        <PageAddress
            {session}
            menus={windowMenus}
            {browsing}
            space={barSpace}
            page={barPage}
            {focused}
            tab={projection.tabIn(barSpace, barTab)}
            activate={barTab ? () => void focus.editLocation(barTab) : undefined}
        />
    </div>
{/snippet}

{#if !projection.space}
    <div class="window-loading"></div>
{:else}
    <!-- Inside Ohm's own window the title bar is the interface's; in a
       development browser the browser's window has one. -->
    {@const space = projection.space}
    {@const session = model.session}
    {@const browsing = model.browsing}
    {@const shell = session.shell}
    {@const host = model}
    {#snippet windowBar()}
        {#if layers.showsPageToolbar}
            <div
                class="page-address-toolbar window-address-toolbar"
                role="group"
                aria-label={layout.addressBarLabel}
                inert={projection.shownSpaceLocked}
                transition:ChromeBarTransition.top={layout.appearance.sidebarOnRight}
            >
                {@render pageBar(space, projection.shownTabId, projection.page, true, true)}
            </div>
        {/if}
    {/snippet}
    <div
        bind:this={layout.windowRoot}
        role={model.isPrivate ? "region" : undefined}
        aria-label={model.isPrivate ? "Private Browsing" : undefined}
        class={[layout.windowClass(space), layout.treatments.classes]}
        class:paper-selection={layout.appearance.tabs.selectedTabStyle.liesOnPaper}
        class:tint-selected-pins={layout.appearance.tabs.tintsSelectedPins}
        class:dim-unloaded={layout.appearance.tabs.dimsUnloadedTabs}
        class:top-address={layout.topAddress}
        class:window-address={layers.hasWindowAddress}
        class:sidebar-right={layout.appearance.sidebarOnRight}
        class:sidebar-reserved={layout.sidebarReserved}
        class:borderless={layout.appearance.isBorderless}
        class:page-fullscreen={layout.fullscreen.active}
        data-native-material={layout.material.isNative}
        style:--window-material-light={layout.material.lightFill}
        style:--window-material-dark={layout.material.darkFill}
        style:--window-material-filter={layout.material.filter}
        data-material-scheme={layout.material.forcedScheme}
        style:--window-inset="{layout.windowInset}px"
        style:--sidebar-gap="{layout.pageSeam}px"
        style:--page-seam="{layout.pageSeam}px"
        style:--page-corner="{layout.pageCorner}px"
        style:--chrome-accent={layout.chromeAccent(space)}
        style:--custom-chrome-accent={layout.customAccent}
        style:--selected-tab-fill={layout.customSelectedFill}
        style:--selected-paper-opacity={layout.appearance.tabs.selectedTabOpacity}
        style:--tab-scale={layout.appearance.tabSize}
        style:--tab-content-scale={layout.appearance.tabContentScale}
        style:--pin-spacing="{layout.appearance.pinSpacing}px"
        style:--sidebar-spacing={layout.appearance.sidebarSpacing.factor}
        style:--sidebar-width="{layout.sidebarWidth}px"
        style:--sidebar-retreat-margin="{SidebarSlotModel.retreatMargin}px"
        style:--pin-fill={layout.treatments.pinFill}
        style:--pin-glow={layout.treatments.pinGlow}
        style:--hover-fill={layout.treatments.hoverFill}
        style:--address-fill={layout.treatments.addressFill}
        style:--address-border={layout.treatments.addressBorder}
    >
        <SpaceBanner spaces={projection.spaces} spaceId={space.id} paints={session.paints} />
        {#if layout.showsSidebar}
            <SidebarSlot
                appearance={session.appearance}
                paints={session.paints}
                presentation={layout.sidebar}
                onPresentation={(next) => layout.showSidebar(next)}
                reservesPage={layout.sidebarReserved}
                onReservation={(reserves) => layout.reserveSidebar(reserves)}
                morph={layout.sidebarMorph}
                width={layout.sidebarWidth}
                onResize={(width) => layout.resizeSidebar(width)}
                onResizeEnded={(width) => layout.commitSidebarWidth(width)}
                spaceId={space.id}
                spaces={projection.spaces}
                {shell}
                edgeHost={layout.edgeHost}
                menuLayer={props.menuLayer}
            >
                <Sidebar
                    {session}
                    {browsing}
                    {space}
                    spaces={projection.spaces}
                    shownTabId={projection.shownTabId}
                    shownTabs={projection.shownTabs}
                    page={projection.page}
                    pagesByTab={projection.pagesByTab}
                    previews={layers}
                    addressInSidebar={!layout.topAddress}
                    showsNavigation={!shell && !layout.topAddress}
                    downloads={shell ? downloads : null}
                    {windowSidebar}
                    {sidebarMenus}
                    utilityPresentation={utilities}
                    docked={layout.sidebar.isDocked}
                    onToggleDock={() => layout.toggleDock()}
                />
            </SidebarSlot>
        {/if}
        <SpaceContentStrip
            spaces={projection.spaces}
            liveId={space.id}
            appearance={session.appearance}
            paints={session.paints}
            shownPins={projection.shownPins(space.id)}
            embedsPages={!!shell}
            onRest={() => focus.restore()}
        >
            {#snippet toolbar()}
                {#if !shell}{@render windowBar()}{/if}
            {/snippet}
            {#snippet render(candidate: SpaceState, live: boolean)}
                <!-- Another Space's cards are its preview in passing, still, as the Mac's. -->
                {@const rowCards = projection.cardsIn(candidate, live)}
                {#snippet overlay()}
                    {#if live}
                        <div class="page-row-overlay">
                            {#if windowSidebar.dialog}
                                <SidebarDialogLayer
                                    {session}
                                    dialog={windowSidebar.dialog}
                                    onDone={() => windowSidebar.answered()}
                                />
                            {/if}
                            <ArtworkCreditsSheet questions={spaceQuestions} />
                            <QuestionSheets questions={windowQuestions} />
                            <Notices shell={shell ?? session.engine?.shellStandIn ?? null} core={session.core} />
                        </div>
                    {/if}
                {/snippet}
                <!-- A locked Space's card holds its lock screen, and none of its pages, until it's unlocked. -->
                {#if projection.isLocked(candidate)}
                    <SpaceAccessView
                        {session}
                        menus={windowMenus}
                        space={candidate}
                        spaces={projection.spaces}
                        passive={!live}
                    >
                        {@render overlay()}
                    </SpaceAccessView>
                {:else}
                    <PageColumns
                        splitColumns={projection.splitColumns}
                        cards={rowCards}
                        focusedTabId={projection.tabIdIn(candidate, live)}
                        accent={candidate.settings.paint.primary}
                        interactive={live}
                        extensionPanels={model.extensionPanels}
                        reorder={{
                            spaceId: candidate.id,
                            enabled:
                                !layout.fullscreen.active &&
                                !palette.isOpen &&
                                !recentTabs.held &&
                                !windowSidebar.dialog &&
                                !windowMenus.showsMenu &&
                                !windowQuestions.current &&
                                !windowPeek.peek,
                        }}
                        onFocus={(tabId, byPointer) => focus.focusCard(tabId, byPointer)}
                    >
                        {#snippet renderCard(tabId: string, card: ColumnCard)}
                            {#if layout.topAddress && rowCards.tabIds.length > 1}
                                {@const cardPage = projection.pageFor(tabId)}
                                <div
                                    class="page-address-toolbar split-address-toolbar"
                                    role="group"
                                    aria-label={layout.splitAddressLabel(projection.tabIn(candidate, tabId))}
                                    transition:ChromeBarTransition.top={layout.appearance.sidebarOnRight}
                                >
                                    {@render pageBar(
                                        candidate,
                                        tabId,
                                        cardPage,
                                        live && card.focused,
                                        tabId === rowCards.tabIds[0],
                                    )}
                                </div>
                            {/if}
                            <SpaceCard
                                {host}
                                space={candidate}
                                {tabId}
                                pages={projection.pages}
                                passive={!live}
                                {card}
                            />
                        {/snippet}
                        {@render overlay()}
                    </PageColumns>
                {/if}
            {/snippet}
            {#each windowPeek.peek ? [windowPeek.peek] : [] as shownPeek (shownPeek.pageId)}
                <PeekLayer
                    {session}
                    menus={windowMenus}
                    linkHover={model.linkHover}
                    peek={shownPeek}
                    spaces={projection.spaces}
                    hidden={!windowPeek.isShown}
                    guestCommitted={windowPeek.hasCommitted(shownPeek.pageId)}
                    painted={windowPeek.hasPainted(shownPeek.pageId)}
                    onClose={() => windowPeek.closeFromPointer()}
                    onEscape={() => windowPeek.closeFromKeyboard()}
                    onOpenIn={(spaceId) => windowPeek.promote(spaceId)}
                    exit={windowPeek}
                />
            {/each}
            {#if model.shareSources.offer}
                {#key model.shareSources.offer.shareId}
                    <ShareSourcePicker
                        {session}
                        sources={model.shareSources}
                        offer={model.shareSources.offer}
                        shownPageId={() => projection.page?.id ?? null}
                    />
                {/key}
            {/if}
        </SpaceContentStrip>
        <!-- The sidebar's edge comes after the page area, whose margin moves the
         window: Chromium lays each box's drag area over those before it. -->
        <div bind:this={layout.edgeHost} class="sidebar-edge-host"></div>
        {#if palette.model}
            {@const bindings = model.currentBindings}
            <CommandPalette model={palette.model} morph={palette.morph} bindings={bindings ?? []} tabs={space.tabs} />
        {/if}
        <DownloadFlights
            downloads={model.liveDownloads}
            profileId={space.profileId}
            shows={layers.showsDownloadFlights}
            {utilities}
            completionProfileId={model.downloadNoticeProfileId}
            files={downloads}
        />
        {#if recentTabs.held}
            {#key recentTabs.held.key}
                <RecentTabSwitcher
                    {session}
                    spaces={projection.spaces}
                    pagesByTab={projection.pagesByTab}
                    {pictures}
                    start={recentTabs.held.start}
                    register={(controls) => recentTabs.register(controls)}
                    onEnd={() => recentTabs.end()}
                />
            {/key}
        {/if}
        <!-- Where the keyboard goes while the recent-tab switcher is held, from the first press on. -->
        <div
            bind:this={recentTabs.keys}
            class="recent-tabs-keys"
            tabindex="-1"
            aria-hidden="true"
            onkeydown={(event) => recentTabs.keyDown(event)}
            onfocusout={() => recentTabs.lostKeys()}
        ></div>
        <ExtensionReviewLayer {session} />
        <!-- The title bar comes last: Chromium lays each box's drag area over
         those before it and doesn't clip them to scrolling, so a page or
         list scrolled up beneath the title bar would otherwise take back
         the stretch that moves the window. -->
        {#if shell}
            <TitleBar {shell}>
                {#snippet leading()}<AppMenuButton menu={model.appMenu} />{/snippet}
                {@render windowBar()}
                {#if !layout.topAddress}
                    <div
                        class="title-bar-navigation-buttons"
                        transition:ChromeBarTransition.sidebar={layout.appearance.sidebarOnRight}
                    >
                        <NavigationButtons
                            {browsing}
                            menus={windowMenus}
                            windowId={session.windowId}
                            page={projection.page}
                        />
                    </div>
                {/if}
            </TitleBar>
        {/if}
        <FullscreenDisclosure fullscreen={layout.fullscreen} />
    </div>
{/if}
