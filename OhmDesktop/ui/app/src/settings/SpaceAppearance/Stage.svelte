<script lang="ts">
    import { motion } from "@ohm/design";

    import { Presence } from "../../animation/Presence";
    import { Timed } from "../../animation/Timed";
    import { BannerLayers } from "../../shell/SpaceBanner";
    import { SpaceIdentityIcon } from "../../spaces/SpaceIdentity";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { OhmLayerFill } from "./OhmLayerFill";
    import FillDot from "./FillDot.svelte";
    import type { SpaceAppearanceModel } from "./SpaceAppearanceModel.svelte";
    import type { SpaceWellFill } from "./SpaceWellFill";
    import { StageModel } from "./StageModel.svelte";

    /**
     * BrowserOhmForgeStage: the Space's icon at 188 on its own sidebar field,
     * shaded toward the trailing edge, its colors beside it, and while More
     * Customization shows a ohm, the ohm's parts' colors under them, with
     * Shuffle and Undo at the top. The stage reads dark whatever the Space.
     * Everything on it is drawn in the paint the core publishes with the Space.
     */
    let { editor, symbol }: { editor: SpaceAppearanceModel; symbol: string } = $props();

    const stage = new StageModel();
    const identityMotion = $derived(Timed.reducesMotion() ? { duration: 0 } : motion.styleChange);
</script>

<!-- BrowserOhmForgeSwatch: a 28-point circle of the fill over its title, which opens its color popover. -->
{#snippet swatch(well: SpaceWellFill)}
    {@const selected = editor.isOpen(well)}
    <button
        type="button"
        class={["forge-swatch", selected && "selected"]}
        title={well.title}
        aria-label={well.title}
        {...{ "aria-description": well.drawn?.label.title }}
        aria-expanded={selected}
        onclick={(event) => editor.toggleWell(well, event.currentTarget)}
    >
        {#if well.drawn}<FillDot fill={well.drawn} size={28} ring />{/if}
        <span class="forge-swatch-title">{well.title}</span>
    </button>
{/snippet}

<!--
  A ohm part's swatch: its color, dimmed where the ohm doesn't draw the
  part, when a press opens the step that adds it instead of a popover.
-->
{#snippet layerSwatch(layer: OhmLayerFill)}
    {@const selected = editor.isOpen(layer)}
    <button
        type="button"
        class={["forge-swatch", selected && "selected", !layer.isDrawn && "undrawn"]}
        title={layer.isDrawn ? layer.title : layer.hint}
        aria-label={layer.title}
        {...{ "aria-description": layer.isDrawn ? layer.drawn?.label.title : layer.hint }}
        aria-expanded={layer.isDrawn ? selected : undefined}
        onclick={(event) => editor.pressLayer(layer, event.currentTarget)}
    >
        {#if layer.drawn}<FillDot fill={layer.drawn} size={28} ring />{/if}
        <span class="forge-swatch-title">{layer.title}</span>
    </button>
{/snippet}

<div class="forge-stage" data-testid="space-forge-stage" {@attach (element) => stage.measure(element)}>
    <div class="forge-stage-field" aria-hidden="true">
        <BannerLayers branding={editor.look} paint={editor.paint} width={stage.size.width} height={stage.size.height} />
        <div class="forge-stage-shade"></div>
    </div>
    <div class="forge-stage-mark" aria-label="Ohm preview" role="img">
        {#key editor.look.iconStyle.name + ":" + symbol}
            <div
                class="forge-stage-identity"
                transition:Presence.transition={{ pose: { opacity: 0 }, timing: identityMotion }}
            >
                <SpaceIdentityIcon {symbol} branding={editor.look} paint={editor.paint} size={188} />
            </div>
        {/key}
    </div>
    <div class="forge-swatch-groups">
        <div class="forge-swatch-group">
            <h4>Colors</h4>
            <div class="forge-swatches">
                {#each editor.stageWells as well (well)}
                    {@render swatch(well)}
                {/each}
            </div>
        </div>
        {#if editor.showsOhm}
            <div class="forge-swatch-group">
                <h4>Ohm</h4>
                <div class="forge-swatches">
                    {#each editor.layers as layer (layer)}
                        {@render layerSwatch(layer)}
                    {/each}
                </div>
            </div>
        {/if}
    </div>
    <div class="forge-tools">
        <button type="button" class="forge-tool" data-testid="space-forge-shuffle" onclick={() => editor.shuffle()}>
            <SymbolIcon name="shuffle" size={12} strokeWidth={2} />
            <span>Shuffle</span>
        </button>
        <button
            type="button"
            class="forge-tool"
            disabled={!editor.canUndo}
            data-testid="space-forge-undo"
            onclick={() => editor.undo()}
        >
            <SymbolIcon name="arrow.uturn.backward" size={12} strokeWidth={2} />
            <span>Undo</span>
        </button>
    </div>
</div>
