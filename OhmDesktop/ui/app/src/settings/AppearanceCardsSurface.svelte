<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { AppearanceCards } from "./AppearanceCards";

    /**
     * An Appearance choice the core leaves to the platform as window previews
     * (`SettingsSurface.addressBarPlacement`, `SettingsSurface.spaceIconDisplay`),
     * one card for each option, as the Mac's `OhmPreviewButton` rows.
     */
    let { row, cards }: { row: SettingsRow; cards: AppearanceCards } = $props();

    const sample = AppearanceCards.sample;
</script>

<div class="settings-layout-choices" role="radiogroup" aria-label={row.title}>
    {#each cards.cards as card, index (card.title)}
        <button
            type="button"
            role="radio"
            aria-checked={card.isChosen}
            tabindex={cards.takesTab(index) ? 0 : -1}
            onclick={() => cards.choose(card)}
            onkeydown={cards.keys(index)}
        >
            <span class="settings-preview-face" aria-hidden="true">
                <span class={["settings-preview-window", cards.cropsToSwitcher && "switcher-crop"]}>
                    {#if !cards.cropsToSwitcher}
                        <span class="preview-caption">{sample.caption}</span>
                        <span class="preview-nav">{sample.navigation}</span>
                        <span class={["preview-address", card.showsBarAbovePage && "above"]}>{sample.address}</span>
                        <span class="preview-pins">{sample.pins}</span>
                        <span class="preview-space">{sample.space}</span>
                        <span class={["preview-page", card.showsBarAbovePage && "below-bar"]}></span>
                    {/if}
                    <span class="preview-tab-list">
                        {#each cards.tabs as tab (tab[1])}
                            <span class="preview-tab"><span>{tab[0]}</span> {tab[1]}</span>
                        {/each}
                    </span>
                    <span class="preview-switcher">
                        {#if card.showsDots}<span>{sample.dots}</span>
                        {:else}
                            <SymbolIcon name="macbook.and.iphone" size={14} /><i></i><i></i><i></i>
                        {/if}
                    </span>
                </span>
            </span>
            {card.title}
        </button>
    {/each}
</div>
