<script lang="ts">
    import type { PaletteRankedRow, ShortcutBinding, TabState } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import { ShortcutKeys } from "../../core/ShortcutKeys";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { TabIconImages } from "../../TabIconImages";
    import type { PaletteInteraction } from "../PaletteInteraction.svelte";
    import { GlyphReplacement } from "./GlyphReplacement";
    import type { PaletteListView } from "./PaletteListView";
    import ProviderIcon from "./ProviderIcon.svelte";

    let {
        model,
        row: ranked,
        bindings,
        tabs,
        list,
    }: {
        model: PaletteInteraction;
        row: PaletteRankedRow;
        bindings: readonly ShortcutBinding[];
        tabs: readonly TabState[];
        list: PaletteListView;
    } = $props();

    const row = $derived(ranked.row);
    const index = $derived(list.index(ranked));
    const selected = $derived(ranked.id === model.selectedId);
    const intent = $derived(ranked.isProminent);
    const opening = $derived(selected ? model.choice(ranked).opening : null);

    /** A tab row wears its tab's icon; a provider row the provider's; any other its symbol. */
    const tab = $derived(row.tabId ? tabs.find((candidate) => candidate.id === row.tabId) : undefined);
    const icon = $derived(row.tabId ? TabIconImages.cached(row.tabId) : null);

    /**
     * What a row says at its end: where it opens while keys are held, else a
     * command's keys, else its kind in the blended list, else what choosing it
     * does.
     */
    const keys = $derived(row.command ? bindings.find((binding) => binding.command === row.command)?.keys : null);
    const endSymbol = $derived(opening?.symbol ?? (intent ? ranked.primary.opening.symbol : "arrow.right"));
</script>

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_interactive_supports_focus -->
<div
    class={["palette-row", selected && "selected"]}
    data-index={index}
    id={list.option(index)}
    role="option"
    aria-selected={selected}
    aria-label={row.title}
    onmousemove={(event) => list.hover(ranked, event)}
    onmousedown={(event) => list.press(ranked, event)}
    onclick={(event) => list.click(ranked, event)}
>
    <span class={["palette-row-icon", intent && "intent"]}>
        {#if icon}
            <img src={icon} width={glyphs.paletteFavicon.size} height={glyphs.paletteFavicon.size} alt="" />
        {:else}
            {#if row.provider}
                <ProviderIcon
                    provider={row.provider}
                    size={intent ? glyphs.paletteIntent.size : glyphs.paletteFavicon.size}
                />
            {:else}
                <SymbolIcon
                    name={tab?.symbol ?? row.symbol}
                    size={intent ? glyphs.paletteIntent.size : glyphs.paletteResult.size}
                />
            {/if}
        {/if}
    </span>
    <div class="palette-row-text">
        <div class="palette-row-title">{row.title}</div>
        {#if row.subtitle}
            <div class="palette-row-detail">{row.subtitle}</div>
        {/if}
    </div>
    <span class="palette-row-spacer"></span>
    <span class="palette-row-trailing">
        {#if opening?.title}
            {#key opening.title}
                <span class="palette-row-opening" transition:GlyphReplacement.label>{opening.title}</span>
            {/key}
        {/if}
        {#if !opening?.title}
            {#if keys}
                <span class="palette-shortcut">{new ShortcutKeys(keys).text}</span>
            {:else}
                {#if ranked.showsCategory}
                    <span class="palette-row-kind">{row.kind.label}</span>
                {:else}
                    {#if row.kind.action}<span class="palette-row-kind">{row.kind.action}</span>{/if}
                {/if}
            {/if}
        {/if}
    </span>
    <span class="palette-row-end">
        {#key endSymbol}
            <span transition:GlyphReplacement.show>
                <SymbolIcon name={endSymbol} size={intent ? glyphs.addressSecurity.size : glyphs.menu.size} />
            </span>
        {/key}
    </span>
</div>
