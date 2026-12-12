<script lang="ts">
    import { PaletteLabel } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { PaletteInteraction } from "../PaletteInteraction.svelte";
    import { PaletteOfferViews } from "./PaletteOfferViews";
    import { PaletteResultListModel } from "./PaletteResultListModel.svelte";
    import ProviderIcon from "./ProviderIcon.svelte";

    /** The provider chips and actions supplied by the core. */
    let { model }: { model: PaletteInteraction } = $props();
    const offers = new PaletteOfferViews(null);
    const { move, enter, leave } = PaletteResultListModel;
    const offered = $derived(offers.present(model.tabWithoutCompletion)?.provider?.provider.name);
</script>

<div
    class="palette-provider-chips"
    role="group"
    aria-label={PaletteLabel.providersTitle.text}
    aria-hidden={model.chips.length === 0 || undefined}
>
    {#each model.chips as chip (chip.provider.name)}
        <button
            animate:move
            in:enter
            out:leave
            type="button"
            class="palette-chip interactive"
            style:--chip-tint={PaletteOfferViews.tint(chip.provider.color)}
            title={chip.title}
            aria-label={chip.title}
            aria-disabled={!model.hasCurrentFrame || undefined}
            onmousedown={(event) => event.preventDefault()}
            onclick={() => model.perform(chip.enter)}
        >
            <ProviderIcon provider={chip.provider} />
            {#if chip.provider.shortcuts[0]}
                <span class="palette-chip-title shortcut">{chip.provider.shortcuts[0]}</span>
            {:else}
                <span class="palette-chip-title">{chip.provider.title}</span>
            {/if}
            {#if offered === chip.provider.name}
                <SymbolIcon name="arrow.right.to.line" size={glyphs.badge.size} />
            {/if}
        </button>
    {/each}
</div>
