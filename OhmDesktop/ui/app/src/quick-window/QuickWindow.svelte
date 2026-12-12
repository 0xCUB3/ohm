<script lang="ts">
    import { untrack } from "svelte";

    import { DesignGlyph, PeekLabel, ShortcutCommand } from "@ohm/contracts";

    import { CommandPalette } from "../palette/CommandPalette";
    import type { Session } from "../Session";
    import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
    import DeveloperPage from "../shell/DeveloperTools/DeveloperPage.svelte";
    import EmbeddedPage from "../shell/EmbeddedPage.svelte";
    import FullscreenDisclosure from "../shell/FullscreenDisclosure.svelte";
    import NavigationButtons from "../shell/NavigationButtons.svelte";
    import Notices from "../shell/Notices.svelte";
    import QuestionSheets from "../shell/questions/QuestionSheets.svelte";
    import ShareSourcePicker from "../shell/ScreenSharing/ShareSourcePicker.svelte";
    import AddressField from "../shell/Sidebar/AddressField.svelte";
    import { SpaceBanner } from "../shell/SpaceBanner";
    import { SurfaceFocus } from "../shell/SurfaceFocus";
    import WindowControls from "../shell/WindowControls.svelte";
    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { QuickWindowModel } from "./QuickWindowModel.svelte";

    /**
     * A Quick Window, as the Mac's `BrowserQuickWindowWindowSurface`: one page
     * of a Space in a compact window over its Space's colours, its bar holding
     * the page's navigation, its address and Open In, and the window's buttons.
     */
    let { session, menuLayer }: { session: Session; menuLayer: MenuLayer } = $props();

    const model = new QuickWindowModel(
        untrack(() => session),
        untrack(() => menuLayer),
    );
    const space = $derived(model.space);
    const palette = $derived(model.palette.model);
</script>

<svelte:window onkeydowncapture={(event) => model.fullscreen.exitOnEscape(event)} />

<div
    class="quick-window"
    class:page-fullscreen={model.fullscreen.active}
    role="dialog"
    aria-label={ShortcutCommand.newQuickWindow.title}
    tabindex="-1"
    {@attach SurfaceFocus.hold(false)}
    class:reads-light={model.readsLight}
    class:reads-dark={!model.readsLight}
    class:borderless={model.borderless}
    style:--chrome-accent={model.accent}
    style:--quick-page-inset={model.pageInset}
    style:--quick-page-seam={model.pageSeam}
    onpointerdown={() => model.recordActivity()}
    onkeydown={() => model.recordActivity()}
>
    <SpaceBanner spaces={model.backdropSpaces} spaceId={space?.id ?? ""} paints={session.paints} />
    <header class="quick-bar">
        <NavigationButtons
            browsing={model.browsing}
            menus={model.menus}
            windowId={session.shellWindowId}
            page={model.page}
        />
        <div class="quick-address page-address-host">
            <AddressField
                space={model.spaceId}
                address={model.address}
                displayAddress={model.displayAddress}
                route={model.displayAddress?.route ?? null}
                oneLine={false}
                site={null}
                reader={model.readerControl}
                secure={model.secure}
                resident={!!model.page}
                loading={model.loading}
                progress={model.progress}
                accent="var(--chrome-accent)"
                activate={() => model.palette.toggle()}
            />
        </div>
        <div
            class="quick-destination peek-destination"
            class:reads-light={model.destinationReadsLight}
            style:--peek-tint={model.destinationTint}
        >
            <button
                class="peek-open-in"
                title={model.destinationHelp}
                disabled={!model.canKeep}
                onclick={() => model.keepHere()}
            >
                {#if space}
                    <SpaceIdentityIcon
                        symbol={space.settings.symbol}
                        branding={space.settings.look}
                        paint={space.settings.paint}
                        size={DesignGlyph.paletteIntent.size}
                    />
                {:else}
                    <SymbolIcon name="square.grid.2x2" size={DesignGlyph.paletteIntent.size} />
                {/if}
                <span class="quick-destination-title">{model.destinationTitle}</span>
            </button>
            {#if space}
                <span class="peek-destination-separator" aria-hidden="true"></span>
                <button
                    class="peek-destination-menu"
                    aria-haspopup="menu"
                    aria-label={PeekLabel.chooseDestinationSpace.text}
                    {...{ "aria-description": model.destination }}
                    title={PeekLabel.openInAnotherSpace.text}
                    disabled={!model.canKeep}
                    onclick={(event) => model.chooseDestination(event.currentTarget)}
                >
                    <SymbolIcon name="chevron.down" size={DesignGlyph.menuAccessory.size} />
                </button>
            {/if}
        </div>
        <WindowControls shell={model.shell} />
    </header>
    <div class="quick-page" bind:this={model.pageHost}>
        {#if model.pageId}
            {#key model.pageId}
                <DeveloperPage
                    {session}
                    pageId={model.pageId}
                    active={true}
                    failure={model.failure}
                    commands={model}
                    menus={model.menus}
                >
                    {#snippet surface(fixedViewport)}
                        {#if !model.failureReplacesPage}
                            <EmbeddedPage {session} pageId={model.pageId} passive={false} {fixedViewport} />
                        {/if}
                    {/snippet}
                </DeveloperPage>
            {/key}
        {/if}
        {#if model.still.image}
            <img class="quick-still" src={model.still.image.url} alt="" draggable={false} />
        {/if}
        {#if model.shareSources.offer}
            {#key model.shareSources.offer.shareId}
                <ShareSourcePicker
                    {session}
                    sources={model.shareSources}
                    offer={model.shareSources.offer}
                    shownPageId={() => model.pageId}
                />
            {/key}
        {/if}
    </div>
    <QuestionSheets questions={model.questions} />
    <div class="quick-overlay">
        <Notices shell={model.shell} core={session.core} />
    </div>
    {#if palette}
        <CommandPalette
            model={palette}
            morph={model.palette.morph}
            bindings={session.state.shortcuts?.bindings ?? []}
            tabs={space?.tabs ?? []}
        />
    {/if}
    <FullscreenDisclosure fullscreen={model.fullscreen} />
</div>

<style>
    /* The window's bar over its Space's colours moves the window, as the Mac's
       Quick Window background does; only what can be pressed takes no part. */
    .quick-window {
        position: relative;
        /* The Space's backdrop lies beneath the window's parts, never beneath the document's ground. */
        isolation: isolate;
        display: grid;
        grid-template-rows: auto minmax(0, 1fr);
        height: 100%;
        overflow: hidden;
        color: var(--fg);
        -webkit-app-region: drag;
    }

    .quick-bar {
        position: relative;
        z-index: 2;
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
        min-width: 0;
        padding-block-start: var(--ohm-space-small);
        padding-inline-start: var(--ohm-space-small);
    }

    .quick-bar :global(button) {
        -webkit-app-region: no-drag;
    }

    .quick-bar :global(.window-controls) {
        height: var(--ohm-layout-address-field-height);
    }

    .quick-address {
        flex: 1 1 auto;
        min-width: 0;
        margin-inline-start: 0;
    }

    .quick-destination {
        flex: 0 1 auto;
        height: var(--ohm-layout-address-field-height);
        border-radius: var(--ohm-radius-control);
        box-shadow: none;
        -webkit-app-region: no-drag;
    }

    .quick-destination :global(.peek-open-in) {
        padding-inline: var(--ohm-layout-quick-destination-inset) var(--ohm-space-small);
    }

    .quick-destination-title {
        max-width: var(--ohm-layout-quick-destination-title-width);
        overflow: hidden;
        text-overflow: ellipsis;
        white-space: nowrap;
    }

    .quick-destination :global(.peek-destination-menu) {
        width: var(--ohm-layout-quick-destination-menu-width);
    }

    .quick-destination :global(button:disabled) {
        opacity: var(--ohm-opacity-disabled);
    }

    .quick-page {
        position: relative;
        z-index: 1;
        margin: var(--ohm-space-small) var(--quick-page-inset) var(--quick-page-inset);
        overflow: hidden;
        border-radius: var(--page-corner);
        box-shadow: 0 0 0 var(--quick-page-seam) var(--ohm-divider);
        -webkit-app-region: no-drag;
    }

    .borderless .quick-page {
        border-radius: 0;
    }

    .quick-still {
        position: absolute;
        inset: 0;
        width: 100%;
        height: 100%;
        object-fit: cover;
        object-position: left top;
        pointer-events: none;
    }

    .quick-overlay {
        position: absolute;
        inset: 0;
        z-index: 3;
        pointer-events: none;
        -webkit-app-region: initial;
    }
</style>
