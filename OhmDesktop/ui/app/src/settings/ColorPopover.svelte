<script lang="ts">
    import { untrack } from "svelte";

    import { SpectrumHue } from "@ohm/contracts";
    import { entranceScale, motion as tokens } from "@ohm/design";

    import { Presence } from "../animation/Presence";
    import { Timed } from "../animation/Timed";
    import { BrandColorStyle } from "../appearance/BrandColorStyle";
    import type { CoreConnection } from "../Session";
    import SymbolIcon from "../SymbolIcon.svelte";
    import AngleKnob from "./AngleKnob.svelte";
    import { BrightnessSliderValue } from "./BrightnessSliderValue.svelte";
    import { ColorFillDraft } from "./ColorFillDraft.svelte";
    import ColorSlider from "./ColorSlider.svelte";
    import ColorWheel from "./ColorWheel.svelte";
    import type { EditedFill } from "./SpaceAppearance/EditedFill";
    import { TextureSliderValue } from "./TextureSliderValue.svelte";

    /**
     * OhmColorPopover's content: the color wheel with a handle for each of
     * the fill's colors; minus and plus under it, with the gradient's direction
     * and the link at either end once there are two colors; the chosen color's
     * Brightness; the Texture where the well has one; and the core's spectrum
     * (`SpectrumHue`). It edits its own copy of the well's fill
     * (`ColorFillDraft`), in which every gradient runs straight, and which reaches
     * the well at most every 33 ms; `flush` hands over what is pending at once,
     * as the popover closes.
     */
    let {
        session,
        well,
        flush,
    }: {
        session: CoreConnection;
        well: EditedFill;
        flush: { current: (() => void) | null };
    } = $props();

    const draft = new ColorFillDraft(
        untrack(() => session),
        untrack(() => well),
        untrack(() => flush),
    );
    const reduced = $derived(Timed.reducesMotion());
    const selectionMotion = $derived(reduced ? { duration: 0 } : tokens.selection);
    const brightness = new BrightnessSliderValue(draft);
    const texture = new TextureSliderValue(
        draft,
        untrack(() => well),
    );
</script>

<div class="color-popover-content">
    <div class="color-popover-wheel-group">
        <ColorWheel {draft} />
        <div class="color-popover-controls">
            <div class="color-popover-count">
                <button
                    type="button"
                    class="color-popover-button"
                    aria-label="Remove Color"
                    title="Remove Color"
                    disabled={!draft.canRemove}
                    onclick={() => draft.remove()}
                >
                    <SymbolIcon name="minus" size={17} strokeWidth={2.25} />
                </button>
                <button
                    type="button"
                    class="color-popover-button"
                    aria-label="Add Color"
                    title="Add Color"
                    disabled={!draft.canAdd}
                    onclick={() => draft.add()}
                >
                    <SymbolIcon name="plus" size={17} strokeWidth={2.25} />
                </button>
            </div>
            {#if draft.showsDirection}
                <div
                    class="color-popover-leading"
                    transition:Presence.transition={{
                        pose: { opacity: 0, scale: entranceScale },
                        timing: selectionMotion,
                    }}
                >
                    <AngleKnob {draft} />
                </div>
            {/if}
            {#if draft.isGradient}
                <div
                    class="color-popover-trailing"
                    transition:Presence.transition={{
                        pose: { opacity: 0, scale: entranceScale },
                        timing: selectionMotion,
                    }}
                >
                    <button
                        type="button"
                        class={["color-link", draft.isLinked && "on"]}
                        data-testid="color-link"
                        aria-label={draft.isLinked ? "Unlink Colors" : "Link Colors"}
                        aria-pressed={draft.isLinked}
                        title={draft.isLinked ? "Unlink Colors" : "Link Colors"}
                        onclick={() => draft.toggleLink()}
                    >
                        <SymbolIcon name="link" size={16} strokeWidth={2.25} />
                    </button>
                </div>
            {/if}
        </div>
    </div>
    <ColorSlider input={brightness} />
    {#if well.texture !== null}
        <ColorSlider input={texture} />
    {/if}
    <div class="color-spectrum" role="group" aria-label="Spectrum">
        {#each SpectrumHue.all as hue (hue.name)}
            {@const selected = draft.isPicked(hue)}
            <span class="color-spectrum-slot">
                <button
                    type="button"
                    class={["color-spectrum-swatch", selected && "selected"]}
                    aria-label={hue.title}
                    aria-pressed={selected}
                    title={hue.title}
                    onclick={() => draft.pick(hue)}
                >
                    <span class="color-spectrum-dot" style:background={BrandColorStyle.css(hue.color)}></span>
                </button>
            </span>
        {/each}
    </div>
</div>
