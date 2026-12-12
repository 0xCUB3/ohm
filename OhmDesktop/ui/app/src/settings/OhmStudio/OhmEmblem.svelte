<script lang="ts">
    import { untrack } from "svelte";

    import { ArtworkEditorLabel, OhmChargeKind, OhmStudioStep } from "@ohm/contracts";

    import { EmojiPicker, Popover } from "../../shell/pickers";
    import { SpaceOhmIcon } from "../../spaces/SpaceIdentity";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { Row, Segmented } from "../controls";
    import type { SpaceAppearanceModel } from "../SpaceAppearance/SpaceAppearanceModel.svelte";
    import ChoiceTile from "./ChoiceTile.svelte";
    import { OhmEmblemModel } from "./OhmEmblemModel.svelte";
    import type { OhmStudioModel } from "./OhmStudioModel.svelte";
    import MenuRow from "./MenuRow.svelte";
    import SymbolPicker from "./SymbolPicker.svelte";

    let { editor, studio }: { editor: SpaceAppearanceModel; studio: OhmStudioModel } = $props();

    const model = new OhmEmblemModel(
        untrack(() => editor),
        untrack(() => studio),
    );
    const searchId = $props.id();
</script>

<div class="ohm-emblem">
    <MenuRow
        title={ArtworkEditorLabel.source.text}
        value={model.sourceName}
        choices={OhmEmblemModel.sources}
        onChange={(name) => model.chooseSource(name)}
        onReset={model.canResetSource ? () => model.resetSource() : null}
    />
    {#if model.showsHeraldry}
        <div class="ohm-emblem-body">
            <label class="ohm-emblem-search-title" for={searchId}>{ArtworkEditorLabel.findEmblem.text}</label>
            <span class="settings-text-field">
                <SymbolIcon name="magnifyingglass" size={13} class="ohm-emblem-search-glyph" />
                <input id={searchId} placeholder={ArtworkEditorLabel.findEmblem.text} bind:value={model.search} />
            </span>
            {#if model.hasEmblems}
                <div class="forge-gallery ohm-emblem-grid">
                    {#each model.shown as symbol (symbol.name)}
                        {@const tile = model.studio.emblemTile(symbol)}
                        <ChoiceTile
                            title={symbol.title}
                            selected={model.wears(symbol)}
                            onChoose={() => model.pickHeraldic(symbol)}
                        >
                            <SpaceOhmIcon branding={tile.look} paint={tile.paint} size={OhmEmblemModel.ohmSize} />
                        </ChoiceTile>
                    {/each}
                </div>
            {:else}
                <p class="ohm-emblem-caption">{ArtworkEditorLabel.noMatchingEmblems.text}</p>
            {/if}
            {#if model.canExpand}
                <button type="button" class="ohm-emblem-more" onclick={() => model.toggleGallery()}>
                    {model.expansionTitle}
                </button>
            {/if}
        </div>
    {/if}
    {#if model.showsSymbols}
        <div class="ohm-emblem-body">
            <SymbolPicker inline current={model.systemSymbol} onChoose={(name) => model.pickSymbol(name)} />
        </div>
    {/if}
    {#if model.showsEmoji}
        <div class="ohm-emblem-body">
            <button
                type="button"
                class="forge-artwork-button"
                aria-label={ArtworkEditorLabel.chooseEmoji.text}
                {...{ "aria-description": model.emojiText }}
                onclick={(event) => model.openEmoji(event)}
            >
                <span class="forge-artwork"><span class="forge-artwork-emoji">{model.emojiText}</span></span>
                <span class="forge-artwork-text">
                    <span class="forge-artwork-title">{OhmChargeKind.emoji.title}</span>
                    <span class="forge-artwork-detail">{ArtworkEditorLabel.changeEmoji.text}</span>
                </span>
                <SymbolIcon name="chevron.right" size={11} strokeWidth={2.5} />
            </button>
            {#each model.emojiPopovers as shown (shown.step)}
                <Popover anchor={shown.anchor} label={OhmStudioStep.emblem.title} onClose={() => model.closeEmoji()}>
                    <EmojiPicker
                        title={OhmStudioStep.emblem.title}
                        current={model.emojiText}
                        resetTitle={null}
                        onChoose={(chosen) => model.pickEmoji(chosen)}
                        onReset={() => model.closeEmoji()}
                    />
                </Popover>
            {/each}
        </div>
    {/if}
    {#if model.showsMonogram}
        <Row title={ArtworkEditorLabel.letters.text}>
            <span class="settings-text-field ohm-monogram-field">
                <input
                    aria-label={ArtworkEditorLabel.letters.text}
                    placeholder={ArtworkEditorLabel.monogramPrompt.text}
                    value={model.letters}
                    maxlength={2}
                    oninput={(event) => model.typeLetters(event)}
                />
            </span>
        </Row>
        <Row title={ArtworkEditorLabel.letterStyle.text}>
            <Segmented
                label={ArtworkEditorLabel.letterStyle.text}
                value={model.letterStyle}
                choices={OhmEmblemModel.letterStyles}
                onChange={(style) => model.chooseStyle(style)}
            />
        </Row>
    {/if}
    {#if model.showsArrangement}
        <MenuRow
            title={ArtworkEditorLabel.arrangement.text}
            value={model.arrangement}
            choices={model.arrangements}
            onChange={(name) => model.chooseArrangement(name)}
            onReset={model.canResetArrangement ? () => model.resetArrangement() : null}
        />
    {/if}
</div>
