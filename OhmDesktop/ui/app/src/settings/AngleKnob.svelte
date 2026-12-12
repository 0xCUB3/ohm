<script lang="ts">
    import { untrack } from "svelte";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { AngleKnobModel } from "./AngleKnobModel.svelte";
    import type { ColorFillDraft } from "./ColorFillDraft.svelte";

    let { draft }: { draft: ColorFillDraft } = $props();

    const knob = new AngleKnobModel(untrack(() => draft));
</script>

<div
    class="angle-knob"
    role="slider"
    tabindex={0}
    aria-label={AngleKnobModel.title}
    title={AngleKnobModel.title}
    aria-valuemin={0}
    aria-valuemax={359}
    aria-valuenow={knob.wholeDegrees}
    aria-valuetext={knob.readout}
    onkeydown={(event) => knob.key(event)}
    onpointerdown={(event) => knob.press(event)}
    onpointermove={(event) => knob.drag(event)}
    onpointerup={(event) => knob.release(event)}
    onpointercancel={() => knob.cancel()}
>
    {#each AngleKnobModel.ticks as index (index)}
        <span class="angle-knob-tick" style:transform={knob.tickTransform(index)}></span>
    {/each}
    <span class="angle-knob-arrow" style:transform="rotate({knob.degrees}deg)">
        <SymbolIcon name="arrow.right" size={11} strokeWidth={2.5} />
    </span>
    <span class={knob.handleClass} style:translate="{knob.left}px {knob.top}px"></span>
</div>
