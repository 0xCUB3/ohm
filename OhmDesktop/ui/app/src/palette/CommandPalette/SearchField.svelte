<script lang="ts">
    import { untrack } from "svelte";

    import { PaletteLabel, type PaletteScope, type SearchProvider, SidebarChromeLabel } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { PaletteInteraction } from "../PaletteInteraction.svelte";
    import type { PaletteListView } from "./PaletteListView";
    import { type PaletteOffer, PaletteOfferViews } from "./PaletteOfferViews";
    import ProviderIcon from "./ProviderIcon.svelte";
    import { SearchFieldModel } from "./SearchFieldModel.svelte";

    let props: {
        model: PaletteInteraction;
        list: PaletteListView;
        embedded: boolean;
        inline?: boolean;
        takesFocus?: boolean;
    } = $props();

    const view = new SearchFieldModel(untrack(() => props));
    const offers = new PaletteOfferViews({ provider: providerOffer, scope: scopeOffer, completion: completionOffer });
    const model = $derived(props.model);
    const field = $derived(view.field);
    const offer = $derived(offers.present(model.tab));
</script>

{#snippet tabHint()}
    <span class="palette-tab-hint">
        <SymbolIcon name="arrow.right.to.line" size={glyphs.badge.size} />{PaletteLabel.tabKey.text}
    </span>
{/snippet}

{#snippet leave()}
    <button
        type="button"
        class="palette-chip-close"
        onclick={() => model.leaveScope()}
        title={model.fieldText.leaveSearchTitle ?? undefined}
        aria-label={model.fieldText.leaveSearchLabel ?? undefined}
    >
        <SymbolIcon name="xmark" size={glyphs.badge.size} />
    </button>
{/snippet}

{#snippet providerPill(provider: SearchProvider, active: boolean)}
    <span class="palette-chip" style:--chip-tint={PaletteOfferViews.tint(provider.color)}>
        <ProviderIcon {provider} />
        <span class="palette-chip-title">{provider.title}</span>
        {#if active}{@render leave()}{/if}
    </span>
{/snippet}

{#snippet scopeChip(scope: PaletteScope, active: boolean)}
    <span class="palette-chip accent">
        <SymbolIcon name={scope.symbol} size={glyphs.badge.size} />
        <span class="palette-chip-title">{scope.title}</span>
        {#if active}{@render leave()}{/if}
    </span>
{/snippet}

{#snippet providerOffer(view: PaletteOffer)}
    {#if view.provider}
        <span class="palette-offer" title={view.provider.tabHint}>
            {@render providerPill(view.provider.provider, false)}
            {@render tabHint()}
        </span>
    {/if}
{/snippet}

{#snippet scopeOffer(view: PaletteOffer)}
    {#if view.scope}
        <span class="palette-offer" aria-label={view.scope.accessibleTitle}>
            {@render scopeChip(view.scope.scope, false)}
            {@render tabHint()}
        </span>
    {/if}
{/snippet}

{#snippet completionOffer(_view: PaletteOffer)}
    <button
        type="button"
        class="palette-offer"
        title={PaletteLabel.acceptCompletionHelp.text}
        aria-label={PaletteLabel.acceptCompletion.text}
        onmousedown={(event) => event.preventDefault()}
        onclick={() => model.acceptCompletion()}
    >
        {@render tabHint()}
    </button>
{/snippet}

<div class="palette-field">
    {#if !props.inline}<SymbolIcon name="magnifyingglass" size={glyphs.paletteSearch.size} class="palette-glyph" />{/if}
    {#if model.provider}{@render providerPill(model.provider, true)}{/if}
    {#if model.scope}{@render scopeChip(model.scope, true)}{/if}
    <div class="palette-input">
        <input
            bind:this={view.native}
            role="combobox"
            aria-label={SidebarChromeLabel.addressAndSearch.text}
            aria-autocomplete="list"
            aria-expanded={view.expanded}
            aria-controls={view.expanded ? props.list.id : undefined}
            aria-activedescendant={view.expanded ? props.list.activeOption : undefined}
            placeholder={model.fieldText.placeholder}
            spellcheck={false}
            autocomplete="off"
            oninput={() => field.report()}
            onselect={() => field.selectionMoved()}
            onkeydown={(event) => field.keydown(event)}
            onkeyup={() => field.selectionMoved()}
            onmouseup={() => field.selectionMoved()}
            oncompositionstart={() => field.compose(true)}
            oncompositionend={() => field.compose(false)}
        />
        {#if view.completion}
            <span bind:this={view.mirror} class="palette-mirror" aria-hidden="true"></span>
            {#key view.completion.suffix}
                <span class="palette-suffix" style:left="{field.left}px" aria-hidden="true">
                    {view.completion.suffix}
                </span>
            {/key}
        {/if}
    </div>
    {#if offer?.draw}{@render offer.draw(offer)}{/if}
    {#if !props.embedded && !props.inline}
        <button
            type="button"
            class="palette-close"
            title={PaletteLabel.close.text}
            aria-label={PaletteLabel.close.text}
            onclick={() => model.dismiss()}
        >
            <SymbolIcon name="xmark" size={glyphs.menu.size} />
        </button>
    {/if}
</div>
