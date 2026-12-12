<script lang="ts" module>
    export type { CardHost } from "./SpaceCardModel.svelte";
</script>

<script lang="ts">
    import type { PageState, SpaceState } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import GettingStartedView from "../guide/GettingStartedView.svelte";
    import SettingsView from "../settings/SettingsView.svelte";
    import SymbolIcon from "../SymbolIcon.svelte";
    import ElementPickerBar from "./ElementBlocking/ElementPickerBar.svelte";
    import FindBar from "./FindBar.svelte";
    import InfoBarStack from "./InfoBars/InfoBarStack.svelte";
    import LinkHoverPreview from "./LinkHoverPreview.svelte";
    import PageCard from "./PageCard.svelte";
    import type { ColumnCard } from "./PageColumns.svelte";
    import PageFailureView from "./PageFailure/PageFailureView.svelte";
    import { type CardHost, SpaceCardModel } from "./SpaceCardModel.svelte";
    import StartPage from "./StartPage.svelte";

    /**
     * One card of the cards a window shows, as the Mac's BrowserSplitCardView:
     * what the core presents for its own tab, focused or not, with the page's
     * find bar and the questions it asks.
     */
    let {
        host,
        space,
        tabId,
        pages,
        passive,
        card,
    }: {
        host: CardHost;
        space: SpaceState;
        tabId: string;
        pages: readonly PageState[];
        passive: boolean;
        card: ColumnCard;
    } = $props();

    const model = new SpaceCardModel({
        get host() {
            return host;
        },
        get space() {
            return space;
        },
        get tabId() {
            return tabId;
        },
        get pages() {
            return pages;
        },
        get passive() {
            return passive;
        },
        get card() {
            return card;
        },
    });
</script>

{#snippet nativeContent()}
    {#if model.drawsSettings}
        <SettingsView
            session={host.session}
            menus={host.menus}
            {tabId}
            spaces={host.spaces}
            shownSpace={space}
            acceptsPasswordActions={!passive && card.focused}
        />
    {/if}
    {#if model.showsGettingStarted}
        {#if passive}
            <div class="getting-started" aria-hidden="true"></div>
        {:else}
            <GettingStartedView session={host.session} menuLayer={host.menuLayer} {tabId} />
        {/if}
    {/if}
    {#if model.showsUnknownNativeView}
        <div class="native-unknown">
            <h2>{model.unsupportedNativeTitle}</h2>
            <p>{model.unsupportedNativeDescription}</p>
        </div>
    {/if}
{/snippet}

{#snippet startPage()}
    <StartPage
        palette={model.palette}
        isPrivate={host.isPrivate}
        bindings={model.startPageBindings}
        tabs={model.startPageTabs}
        obscured={host.obscured}
        takesFocus={model.startPageTakesFocus}
    />
{/snippet}

{#snippet failure()}
    {#if model.failure}
        <PageFailureView subject={model.failure} {passive} />
    {/if}
{/snippet}

{#snippet mirrored()}
    <button
        type="button"
        class="mirrored-page"
        {...{ "aria-description": model.mirroredHint }}
        onclick={() => model.claimPage()}
    >
        {#if model.mirroredPicture}
            <img src={model.mirroredPicture} alt="" draggable={false} />
        {/if}
        <span class="mirrored-label">
            <SymbolIcon name="rectangle.on.rectangle" size={glyphs.toolbar.size} />
            {model.mirroredLabel}
        </span>
    </button>
{/snippet}

<PageCard
    session={host.session}
    pageId={model.pageId}
    menus={host.menus}
    commands={host.commands.context}
    showsFailure={!!model.failure}
    developerFailure={model.developerFailure}
    {passive}
    focused={card.focused}
    transition={card.transition}
    fixedViewport={card.fixedViewport}
    startPage={model.isMirrored
        ? mirrored
        : model.showsNative
          ? nativeContent
          : model.showsStartPage
            ? startPage
            : model.failureReplacesPage && !model.developerFailure
              ? failure
              : null}
>
    {#if !model.isMirrored}
        {#if !model.failureReplacesPage && !model.developerFailure}
            {@render failure()}
        {/if}
        {#if model.infoBarPageId}
            <InfoBarStack bars={host.infoBars} pageId={model.infoBarPageId} />
        {/if}
        {#if model.findSession}
            <FindBar session={model.findSession} />
        {/if}
        <LinkHoverPreview hover={model.linkHover} />
        {#if model.elementPicker}
            <ElementPickerBar picker={model.elementPicker} />
        {/if}
    {/if}
</PageCard>

<style>
    .mirrored-page {
        position: absolute;
        inset: 0;
        display: grid;
        place-items: center;
        width: 100%;
        overflow: hidden;
        border: 0;
        background: light-dark(rgb(var(--ohm-canvas-light)), rgb(var(--ohm-canvas-dark)));
        color: var(--ohm-display-ink);
        cursor: pointer;
    }

    .mirrored-page img {
        position: absolute;
        inset: 0;
        width: 100%;
        height: 100%;
        object-fit: cover;
        filter: blur(12px);
    }

    .mirrored-page::after {
        position: absolute;
        inset: 0;
        background: light-dark(var(--ohm-material-ultra-thin-light), var(--ohm-material-ultra-thin-dark));
        content: "";
    }

    .mirrored-label {
        position: relative;
        z-index: 1;
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
        padding: var(--ohm-space-large);
        border-radius: var(--ohm-radius-control);
        background: var(--ohm-flyout);
        font: var(--ohm-type-control-title);
    }

    .mirrored-page:hover .mirrored-label {
        background: color-mix(in srgb, var(--ohm-flyout), currentColor calc(var(--ohm-opacity-hover) * 100%));
    }

    .mirrored-page:active .mirrored-label {
        background: color-mix(in srgb, var(--ohm-flyout), currentColor calc(var(--ohm-opacity-selection) * 100%));
    }
</style>
