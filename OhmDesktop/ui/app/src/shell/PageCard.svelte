<script lang="ts">
    import { type Snippet, untrack } from "svelte";

    import type { Timing } from "../animation/MotionTypes";
    import type { Session } from "../Session";
    import type { PageStill } from "../spaces/PageStills";
    import type { CoreMenuPresenter } from "./ContextMenu/CoreMenuPresenter";
    import DeveloperPage from "./DeveloperTools/DeveloperPage.svelte";
    import EmbeddedPage from "./EmbeddedPage.svelte";
    import { PageCardModel } from "./PageCardModel.svelte";
    import type { PageFailureSubject } from "./PageFailure/PageFailureSubject";
    import LoginPrompt from "./prompts/LoginPrompt.svelte";
    import { WindowPrompts } from "./prompts/WindowPrompts.svelte";
    import type { WindowCommandContext } from "./WindowCommandContext";

    /**
     * The page card, clipped to Ohm's corners. Inside Ohm's Chromium it holds
     * the page's own surface, embedded into this document, so the card clips,
     * layers over and animates the page as SwiftUI does the Mac's page view. In
     * an ordinary browser frames stand in, and every live page keeps its frame so
     * moving between tabs keeps each page's state. What the page asks of the
     * person (`children`) layers over it.
     */
    let {
        session,
        pageId,
        startPage,
        passive = false,
        focused = true,
        transition,
        fixedViewport = false,
        menus,
        commands,
        showsFailure = false,
        developerFailure = null,
        children,
    }: {
        session: Session;
        /** The page the card shows, or null where the tab shows none. */
        pageId: string | null;
        /** The Start Page the card shows in place of a page, or null. */
        startPage: Snippet | null;
        /** Whether the card is another Space's, drawn still while the Space pager passes it. */
        passive?: boolean;
        /** Whether the card is the one of a split the window's chrome speaks for, which takes the keyboard. */
        focused?: boolean;
        /** How the card moves into a new place: the row's choice, or the window chrome's. */
        transition?: Timing;
        /** Sizes the guest from its layout box even while the card moves. */
        fixedViewport?: boolean;
        menus?: CoreMenuPresenter;
        commands?: WindowCommandContext;
        showsFailure?: boolean;
        developerFailure?: { readonly pageId: string; readonly subject: PageFailureSubject } | null;
        children?: Snippet;
    } = $props();

    const model = new PageCardModel(
        untrack(() => session),
        {
            get pageId() {
                return pageId;
            },
            get hasStartPage() {
                return startPage !== null;
            },
            get passive() {
                return passive;
            },
            get focused() {
                return focused;
            },
            get transition() {
                return transition;
            },
        },
    );
    const login = WindowPrompts.of(untrack(() => session))?.login;
    const developerPageId = $derived(developerFailure?.pageId ?? pageId);
    const loginPrompt = $derived(focused && !passive && !model.held ? login?.forPage(pageId) : null);
</script>

<!-- A page's still, at its card's size in CSS pixels, so each of its pixels lands on one of the screen's. -->
{#snippet stillImage(image: PageStill, going: boolean, onGone?: () => void)}
    <img
        class={`page-still${going ? " going" : ""}`}
        src={image.url}
        alt=""
        draggable={false}
        style:width="{image.width}px"
        style:height="{image.height}px"
        ontransitionend={going ? onGone : undefined}
    />
{/snippet}

<!--
  A development browser's stand-in for embedded pages: frames, which the
  focused card keeps for every live page so moving between tabs keeps each
  page's state, and a split's other cards for their own page alone.
-->
{#snippet framedPages()}
    {#each model.framedPages as page (page.id)}
        <iframe
            class="page-frame"
            sandbox="allow-forms allow-scripts"
            src={page.url}
            title={page.url}
            data-hidden={page.id === pageId ? undefined : ""}
            style:visibility={page.id === pageId ? "visible" : "hidden"}
            style:zoom={page.frameZoom}
        ></iframe>
    {/each}
{/snippet}

{#snippet embedded(previewViewport = false)}
    {#if pageId || !developerFailure}
        <EmbeddedPage
            {session}
            {pageId}
            passive={passive || !focused}
            asleep={!!model.still}
            fixedViewport={fixedViewport || previewViewport}
        />
    {/if}
{/snippet}

<main
    bind:this={model.card}
    tabindex="-1"
    class={`page-card${model.clear ? " clear" : ""}${passive ? " passive" : ""}${model.still ? " still" : ""}`}
>
    {#if model.usesEmbeddedSurface}
        {#if !model.waiting}
            {#if developerPageId && !startPage && menus && commands}
                {#key developerPageId}
                    <DeveloperPage
                        {session}
                        pageId={developerPageId}
                        failure={developerFailure?.subject}
                        active={!passive}
                        {showsFailure}
                        {menus}
                        {commands}
                        surface={embedded}
                    />
                {/key}
            {:else}
                {@render embedded()}
            {/if}
        {/if}
    {:else}
        {#if !passive}
            {@render framedPages()}
        {/if}
    {/if}
    {#if model.still}
        {@render stillImage(model.still, false)}
    {/if}
    {#if model.cover}
        {@render stillImage(model.cover.still, model.cover.going, () => model.coverGone())}
    {/if}
    {@render startPage?.()}
    {@render children?.()}
    {#if login && loginPrompt}
        <LoginPrompt prompts={login} current={loginPrompt} />
    {/if}
    {#if model.held}
        <div class="page-cover"></div>
    {/if}
</main>
