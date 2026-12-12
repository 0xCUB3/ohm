<script lang="ts">
    import { untrack } from "svelte";

    import type { GuideChapter, TabState } from "@ohm/contracts";

    import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
    import PageColumns from "../shell/PageColumns.svelte";
    import QuestionSheets from "../shell/questions/QuestionSheets.svelte";
    import { Sidebar, TabIcon } from "../shell/Sidebar";
    import SidebarDialogLayer from "../shell/SidebarDialogs.svelte";
    import { WindowSplitColumns } from "../shell/WindowSplitColumns";
    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import SymbolIcon from "../SymbolIcon.svelte";
    import Fits from "./Fits.svelte";
    import type { PracticeSession } from "./PracticeSession.svelte";
    import { PracticeWindowModel } from "./PracticeWindowModel.svelte";

    /**
     * BrowserGettingStartedPracticeWindow: a small window, three dots and a
     * title over the practice's sidebar and its document area, where the shown
     * tab's card stands, or a split's cards side by side.
     */
    let {
        practice,
        menuLayer,
        chapter,
        width,
    }: {
        practice: PracticeSession;
        /** The window's menu layer, which the practice sidebar's menus open on. */
        menuLayer: MenuLayer;
        chapter: GuideChapter;
        width: number;
    } = $props();

    const model = new PracticeWindowModel(
        untrack(() => practice),
        untrack(() => menuLayer),
    );
    // What saves the shares a drag between the split's cards chose, as the window's split does.
    const splitColumns = new WindowSplitColumns(model.session);
</script>

{#snippet sampleDocument(tab: TabState)}
    {@const doc = model.documentFor(tab)}
    {#if doc.symbol}
        <span class="practice-art sage"><SymbolIcon name={doc.symbol} size={54} strokeWidth={0.75} /></span>
    {/if}
    <h3 class={doc.showsSplitRearrange ? "practice-display packing" : "practice-display trail"}>{doc.heading}</h3>
    {#if doc.detail}
        <p class="practice-secondary">
            {#each model.detailLines(doc) as line, index (line)}{#if index > 0}<br />{/if}{line}{/each}
        </p>
    {/if}
    {#if doc.itemSymbol}
        {#each doc.items as item (item.name)}
            <span class="practice-check"><SymbolIcon name={doc.itemSymbol} size={13} />{item.text}</span>
        {/each}
    {/if}
{/snippet}

{#snippet moveButtons(tab: TabState)}
    <button
        type="button"
        class="setup-button secondary"
        disabled={!model.canMove(tab.id, -1)}
        data-testid="guide-move-left"
        onclick={(event) => model.moveCard(event, tab.id, -1)}
    >
        <SymbolIcon name="arrow.left" size={13} />{model.moveLeftTitle}
    </button>
    <button
        type="button"
        class="setup-button secondary"
        disabled={!model.canMove(tab.id, 1)}
        data-testid="guide-move-right"
        onclick={(event) => model.moveCard(event, tab.id, 1)}
    >
        <SymbolIcon name="arrow.right" size={13} />{model.moveRightTitle}
    </button>
{/snippet}

{#snippet splitPrompt()}
    <span class="practice-art sky"><SymbolIcon name="rectangle.split.2x1" size={44} strokeWidth={0.75} /></span>
    <h3 class="practice-display">{model.splitPromptTitle}</h3>
    <p class="practice-lead">{model.splitPromptDetail}</p>
    <span>
        <button
            type="button"
            class="setup-button primary"
            data-testid="guide-make-split"
            onclick={(event) => model.makeSplit(event)}
        >
            <SymbolIcon name={model.makeSplitAction.symbol} size={13} />{model.makeSplitAction.title}
        </button>
    </span>
{/snippet}

{#snippet splitRearrange(tab: TabState)}
    <span class="practice-art sage"><SymbolIcon name="arrow.left.arrow.right" size={32} strokeWidth={1.25} /></span>
    <h3 class="practice-display small">{model.splitRearrangeTitle}</h3>
    <p class="practice-secondary">{model.splitRearrangeDetail}</p>
    {#key tab.id}
        <Fits>
            {#snippet wide()}{@render moveButtons(tab)}{/snippet}
            {#snippet narrow()}{@render moveButtons(tab)}{/snippet}
        </Fits>
    {/key}
    {#if model.moveShortcutText}
        <p class="practice-shortcut">{model.moveShortcutText}</p>
    {/if}
{/snippet}

{#snippet splitFocus(tab: TabState)}
    <span class="practice-art sky"><SymbolIcon name="cursorarrow" size={32} strokeWidth={1.25} /></span>
    <h3 class="practice-display small">{model.splitFocusTitle}</h3>
    <p class="practice-secondary">{model.splitFocusDetail}</p>
    <span>
        <button
            type="button"
            class="setup-button secondary"
            data-testid="guide-focus-{tab.id}"
            onclick={(event) => model.focusCard(event, tab.id)}
        >
            <SymbolIcon name="cursorarrow.click" size={13} />{model.focusThisCardTitle}
        </button>
    </span>
    {#if model.focusShortcutText}
        <p class="practice-shortcut">{model.focusShortcutText}</p>
    {/if}
    <hr />
    <p class="practice-secondary small">{model.splitHoverNote}</p>
{/snippet}

{#snippet splitCardGuide(tab: TabState)}
    {#if model.showsSplitRearrange(tab)}
        {@render splitRearrange(tab)}
    {:else}
        {@render splitFocus(tab)}
    {/if}
{/snippet}

{#snippet splitInstructions(tab: TabState)}
    {#if model.needsSecondSplitCard}
        {@render splitPrompt()}
    {:else}
        {@render splitCardGuide(tab)}
    {/if}
{/snippet}

{#snippet practiceDocument(tab: TabState)}
    <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
    <div class="practice-document" data-testid="practice-document-{tab.id}" onclick={() => model.focusTab(tab.id)}>
        <div class="practice-document-title">
            <TabIcon session={model.session} {tab} pageId={null} size={18} />
            <span>{tab.displayTitle}</span>
        </div>
        <hr />
        <div class="practice-document-body">
            {#if chapter.showsSplit}
                {@render splitInstructions(tab)}
            {:else}
                {@render sampleDocument(tab)}
            {/if}
        </div>
        <span class="practice-document-label">{model.documentLabel(chapter)}</span>
    </div>
{/snippet}

{#if model.space && model.window}
    {@const space = model.space}
    <div class="practice-window" data-practice-window="true" data-testid="practice-window">
        <div class="practice-window-chrome">
            <span class="practice-window-dots" aria-hidden="true">
                {#each PracticeWindowModel.chromeDots as color (color)}
                    <span style:background={color}></span>
                {/each}
            </span>
            <span class="practice-window-title"><SymbolIcon name="leaf" size={12} />{model.windowTitle}</span>
            <span class="practice-window-brand">{model.brandName}</span>
        </div>
        <div class="practice-window-body">
            <div
                class="practice-sidebar-column"
                style:width={model.columnWidthStyle(width, chapter)}
                style:flex-grow={model.columnFlexGrow(width, chapter)}
            >
                <div class="practice-sidebar-header">
                    <SpaceIdentityIcon
                        symbol={space.settings.symbol}
                        branding={space.settings.look}
                        paint={space.settings.paint}
                        size={30}
                    />
                    <span>
                        <strong>{model.spaceTitle}</strong>
                        <small>{model.spaceSubtitle}</small>
                    </span>
                </div>
                <Sidebar
                    session={model.session}
                    browsing={model.browsing}
                    {space}
                    spaces={[space]}
                    shownTabId={model.shownTabId}
                    shownTabs={model.shownTabs}
                    page={null}
                    pagesByTab={model.emptyPages}
                    showsNavigation={false}
                    downloads={null}
                    docked
                    windowSidebar={model.sidebar}
                    sidebarMenus={model.menus}
                    onToggleDock={() => model.ignoreDockToggle()}
                    practice={model.practice}
                />
            </div>
            {#if model.showsDocumentArea(width, chapter)}
                <div class="practice-document-area">
                    {#if model.showsClearedState}
                        <div class="practice-unavailable" data-testid="practice-cleared">
                            <SymbolIcon name="sun.max" size={34} />
                            <strong>{model.clearedTitle}</strong>
                            <span>{model.clearedDetail}</span>
                        </div>
                    {:else}
                        <PageColumns
                            {splitColumns}
                            cards={model.cards}
                            focusedTabId={model.shownTabId}
                            accent={PracticeWindowModel.coral}
                            interactive
                            onFocus={(tabId: string, byPointer: boolean) => model.focusColumn(tabId, byPointer)}
                        >
                            {#snippet renderCard(tabId: string)}
                                {@const tab = model.tabIn(space, tabId)}
                                {#if tab}
                                    {@render practiceDocument(tab)}
                                {/if}
                            {/snippet}
                        </PageColumns>
                    {/if}
                </div>
            {/if}
        </div>
        {#if model.sidebar.dialog}
            <SidebarDialogLayer
                session={model.session}
                dialog={model.sidebar.dialog}
                onDone={() => model.finishDialog()}
            />
        {/if}
        <QuestionSheets questions={model.questions} />
    </div>
{/if}
