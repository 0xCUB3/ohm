<script lang="ts">
    import { PaletteMorph } from "../PaletteMorph.svelte";
    import { PaletteListView, type PaletteProps } from "./PaletteListView";
    import { PaletteResultArea } from "./PaletteResultArea";
    import ProviderChips from "./ProviderChips.svelte";
    import ResultList from "./ResultList.svelte";
    import SearchField from "./SearchField.svelte";

    /**
     * The palette in place on a Start Page, as the Mac's embedded presentation:
     * no scrim and no close button, Escape only leaves a scope or a completion,
     * and the results show below the field once there are some, up to the
     * overlay's tallest.
     */
    let {
        model,
        bindings,
        tabs,
        obscured,
        takesFocus,
    }: PaletteProps & {
        /** Whether the overlay palette covers this one, which then hides from assistive technology. */
        readonly obscured: boolean;
        /** Whether the field takes the keyboard as it opens, as the focused card's does. */
        readonly takesFocus: boolean;
    } = $props();
    const listId = $props.id();
    const list = $derived(new PaletteListView(model, listId));
    const morph = PaletteMorph.withinWindow();
    const showsResults = $derived(model.rows.length > 0);
</script>

<div
    class={["palette-card embedded", morph?.overlayPresent && "overlaid"]}
    {@attach (element) => morph?.rememberStartPage(model.origin.tabId, element)}
    aria-hidden={obscured || undefined}
    inert={obscured}
>
    <SearchField {model} embedded {takesFocus} {list} />
    {#if model.chips.length > 0}
        <ProviderChips {model} />
    {/if}
    {#if showsResults}
        <div class="palette-divider"></div>
    {/if}
    <ResultList
        {model}
        {bindings}
        {tabs}
        {list}
        size={PaletteResultArea.growing(PaletteListView.metrics.maximumResultAreaHeight)}
    />
</div>
