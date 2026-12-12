<script lang="ts">
    import { untrack } from "svelte";

    import { ArtworkEditorLabel, SetupLabel, SpaceHouseStyle } from "@ohm/contracts";

    import { EmojiPicker, Popover } from "../../shell/pickers";
    import { SpaceOhmIcon } from "../../spaces/SpaceIdentity";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { Segmented } from "../controls";
    import { ChoiceTile, SymbolPicker } from "../OhmStudio";
    import { SpaceIconPickerModel, type SpaceIconPickerProps } from "./SpaceIconPickerModel.svelte";

    const props: SpaceIconPickerProps = $props();
    const picker = new SpaceIconPickerModel(untrack(() => props));
</script>

<div class="settings-card forge-icon">
    <div class="forge-icon-kind" data-testid="space-icon-kind">
        <Segmented
            label={SetupLabel.spaceIcon.text}
            value={picker.current}
            choices={SpaceIconPickerModel.choices}
            onChange={(option) => option.choose(picker)}
        />
    </div>
    {#if picker.artwork}
        <button
            bind:this={picker.button}
            type="button"
            class="forge-artwork-button"
            aria-label={picker.artwork.label}
            onclick={() => picker.openCurrent()}
        >
            <span class="forge-artwork">
                {#if picker.artwork.emoji}<span class="forge-artwork-emoji">
                        {picker.artwork.emoji}
                    </span>{:else}<SymbolIcon name={picker.artwork.symbol} size={24} />{/if}
            </span>
            <span class="forge-artwork-text">
                <span class="forge-artwork-title">{picker.artwork.title}</span>
                <span class="forge-artwork-detail">{picker.artwork.detail}</span>
            </span>
            <SymbolIcon name="chevron.right" size={11} strokeWidth={2.5} />
        </button>
    {:else}
        <div class="forge-starters" data-testid="space-starter-ohms">
            {#each SpaceHouseStyle.all as style (style.name)}
                <div class="forge-starter-group">
                    <h4 class="forge-caps">{style.title}</h4>
                    <div class="forge-gallery">
                        {#each picker.houses(style) as tile (tile.house.name)}
                            <ChoiceTile
                                title={tile.house.title}
                                selected={picker.wears(tile.house)}
                                onChoose={() => picker.apply(tile.house)}
                            >
                                <SpaceOhmIcon branding={tile.house.look} paint={tile.paint} size={56} />
                            </ChoiceTile>
                        {/each}
                    </div>
                </div>
            {/each}
        </div>
    {/if}
    {#each picker.emojiPopovers as shown (shown.option)}
        <Popover anchor={shown.anchor} label={ArtworkEditorLabel.spaceIcon.text} onClose={() => picker.close()}>
            <EmojiPicker
                title={ArtworkEditorLabel.spaceIcon.text}
                current={picker.emoji}
                resetTitle={null}
                onChoose={(chosen) => picker.chooseEmoji(chosen)}
                onReset={() => picker.close()}
            />
        </Popover>
    {/each}
    {#each picker.symbolPopovers as shown (shown.option)}
        <Popover anchor={shown.anchor} label={ArtworkEditorLabel.systemSymbols.text} onClose={() => picker.close()}>
            <SymbolPicker
                current={picker.currentSymbol}
                onChoose={(name) => picker.chooseSymbol(name)}
                onDone={() => picker.close()}
            />
        </Popover>
    {/each}
</div>
