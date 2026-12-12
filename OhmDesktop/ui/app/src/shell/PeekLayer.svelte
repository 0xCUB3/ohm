<script lang="ts" module>
    export type { Peek, PeekExit } from "./WindowPeek.svelte";
</script>

<script lang="ts">
    import { untrack } from "svelte";

    import { PeekLabel, SettingsSection } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import { SpaceIdentityIcon } from "../spaces/SpaceIdentity";
    import SymbolIcon from "../SymbolIcon.svelte";
    import DeveloperPage from "./DeveloperTools/DeveloperPage.svelte";
    import { EmbeddedPageSurfaces } from "./EmbeddedPageSurfaces";
    import LinkHoverPreview from "./LinkHoverPreview.svelte";
    import PageHistorySwipeIndicator from "./PageHistorySwipeIndicator.svelte";
    import PageLoadingCover from "./PageLoadingCover.svelte";
    import { PeekLayerModel, type PeekLayerProps } from "./PeekLayerModel.svelte";
    import { SurfaceFocus } from "./SurfaceFocus";
    import { WindowCommands } from "./WindowCommands";

    const props: PeekLayerProps = $props();
    const model = new PeekLayerModel(
        untrack(() => props),
        EmbeddedPageSurfaces.shared,
    );
    const space = $derived(model.space);
    const swipe = $derived(props.session.historySwipes.forPage(props.peek.pageId));
    const commands = untrack(() => WindowCommands.of(props.session)?.context);
    const stackEntrance = model.motion.enter;
    const stackExit = model.motion.leave;
</script>

{#snippet embedded()}
    <embed
        bind:this={model.element}
        class="page-frame"
        class:page-frame-fullscreen={model.isFullscreen}
        type="application/x-chromium-surface-embed"
        data-content-id={model.content}
        data-allow-pinch-zoom=""
        tabindex={0}
        aria-label={SettingsSection.peek.title}
        style:opacity={model.canReveal ? 1 : 0}
    />
    {#if swipe}
        <PageHistorySwipeIndicator feedback={swipe} />
    {/if}
{/snippet}

<div
    class="peek-layer"
    class:hidden={props.hidden || model.unpicturedHandoff}
    class:pulling={model.isPulling}
    inert={props.hidden || model.isPulling}
    aria-hidden={props.hidden || model.isPulling || undefined}
>
    <div
        class="peek-scrim"
        style:background={model.scrimBackground}
        aria-hidden="true"
        onclick={() => model.close()}
    ></div>
    <div
        bind:this={model.stack}
        class="peek-stack"
        role="dialog"
        aria-modal={(!props.hidden && !model.isPulling) || undefined}
        tabindex="-1"
        {@attach !props.hidden && !model.isPulling ? SurfaceFocus.hold(true, ".peek-close") : undefined}
        aria-label={model.sourceLabel}
        onkeydown={(event) => model.keyDown(event)}
        style:--peek-share={model.share}
        in:stackEntrance
        out:stackExit
    >
        <div class="peek-bar" inert={model.isPromoting}>
            <button
                class="peek-close"
                aria-label={PeekLabel.close.text}
                title={PeekLabel.closeHelp.text}
                onclick={() => model.close()}
            >
                <SymbolIcon name="xmark" size={glyphs.toolbar.size} strokeWidth={glyphs.toolbar.strokeWidth} />
            </button>
            <div
                class="peek-destination"
                class:reads-light={model.readsLight}
                class:tinted={model.barTint}
                style:--peek-tint={model.barTint}
            >
                <button
                    class="peek-open-in"
                    aria-label={PeekLabel.openIn.text}
                    {...{ "aria-description": model.destination }}
                    title={model.destinationHelp}
                    onclick={() => model.openIn()}
                >
                    {#if space}
                        <SpaceIdentityIcon
                            symbol={space.settings.symbol}
                            branding={space.settings.look}
                            paint={space.settings.paint}
                            size={22}
                        />
                    {:else}
                        <SymbolIcon name="square.grid.2x2" size={glyphs.toolbar.size} />
                    {/if}
                    <span>{PeekLabel.openIn.text}</span>
                </button>
                <span class="peek-destination-separator" aria-hidden="true"></span>
                <button
                    class="peek-destination-menu"
                    aria-haspopup="menu"
                    aria-label={PeekLabel.chooseDestinationSpace.text}
                    {...{ "aria-description": model.destination }}
                    title={PeekLabel.openInAnotherSpace.text}
                    onclick={(event) => model.chooseDestination(event.currentTarget)}
                >
                    <SymbolIcon
                        name="chevron.down"
                        size={glyphs.menuAccessory.size}
                        strokeWidth={glyphs.menuAccessory.strokeWidth}
                    />
                </button>
            </div>
        </div>
        <div bind:this={model.card} class="peek-card" inert={model.isPromoting}>
            {#if model.content && model.atRest && !model.handedOff}
                {#if commands}
                    {#key props.peek.pageId}
                        <DeveloperPage
                            session={props.session}
                            pageId={props.peek.pageId}
                            active={!props.hidden && !model.isPromoting}
                            {commands}
                            menus={props.menus}
                            surface={embedded}
                        />
                    {/key}
                {:else}
                    {@render embedded()}
                {/if}
            {:else}
                {#if model.frame}
                    {#key model.frame}
                        <iframe
                            bind:this={model.element}
                            class="page-frame"
                            sandbox="allow-forms allow-scripts"
                            title={SettingsSection.peek.title}
                            src={model.frame}
                            onload={(event) => model.loaded(event)}
                        ></iframe>
                    {/key}
                {/if}
            {/if}
            {#if model.guest}
                <PageLoadingCover
                    session={props.session}
                    pageId={props.peek.pageId}
                    hidden={props.hidden || model.handedOff}
                />
            {/if}
            {#if model.still}
                <img class="peek-still" src={model.still} alt="" />
            {:else if model.returnStill}
                <img class="peek-still returning-only" src={model.returnStill} alt="" />
            {/if}
            <LinkHoverPreview hover={model.linkHover} />
        </div>
    </div>
</div>
