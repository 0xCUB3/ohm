<script lang="ts">
    import { untrack } from "svelte";

    import { Grain } from "../shell/SpaceBanner";
    import { ColorSliderModel } from "./ColorSliderModel.svelte";
    import type { ColorSliderValue } from "./ColorSliderValue";

    let { input }: { input: ColorSliderValue } = $props();

    const slider = new ColorSliderModel(untrack(() => input));
</script>

<div
    bind:this={slider.element}
    class="color-slider"
    role="slider"
    tabindex={0}
    aria-label={input.title}
    title={input.title}
    aria-valuemin={0}
    aria-valuemax={100}
    aria-valuenow={slider.percent}
    aria-valuetext={`${slider.percent}%`}
    onkeydown={(event) => slider.key(event)}
    onpointerdown={(event) => slider.press(event)}
    onpointermove={(event) => slider.drag(event)}
    onpointerup={(event) => slider.release(event)}
    onpointercancel={() => slider.cancel()}
>
    <span class="color-slider-track color-inset slim" style:background={slider.gradient}>
        {#if input.showsGrain}
            <span class="color-slider-grain">
                <Grain width={slider.width} height={14} opacity={0.38} />
            </span>
        {/if}
    </span>
    <span class={slider.thumbClass} style:translate="{slider.thumbLeft}px" style:background={slider.thumbColor}></span>
</div>
