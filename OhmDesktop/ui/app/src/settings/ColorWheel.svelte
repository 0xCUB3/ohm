<script lang="ts">
    import { untrack } from "svelte";

    import { SetupLabel } from "@ohm/contracts";

    import { Presence } from "../animation/Presence";
    import { BrandColorStyle } from "../appearance/BrandColorStyle";
    import { metrics } from "./color-popover";
    import type { ColorFillDraft } from "./ColorFillDraft.svelte";
    import { ColorWheelModel } from "./ColorWheelModel.svelte";

    let { draft }: { draft: ColorFillDraft } = $props();

    const wheel = new ColorWheelModel(untrack(() => draft));
</script>

<div
    bind:this={wheel.element}
    class="color-wheel"
    role="group"
    aria-label={SetupLabel.spaceColors.text}
    style:height="{metrics.wheelHeight}px"
    onpointerdown={(event) => wheel.press(event)}
    onpointermove={(event) => wheel.drag(event)}
    onpointerup={(event) => wheel.release(event)}
    onpointercancel={(event) => wheel.release(event)}
    onlostpointercapture={(event) => wheel.release(event)}
>
    <span
        class="color-wheel-place"
        style:left="{wheel.center.x - wheel.side / 2}px"
        style:top="{wheel.center.y - wheel.side / 2}px"
    >
        <span class="color-wheel-surface color-inset" style:width="{wheel.side}px" style:height="{wheel.side}px">
            <canvas
                style:width="{wheel.side}px"
                style:height="{wheel.side}px"
                {@attach (element) => wheel.paint(element)}
            ></canvas>
        </span>
    </span>
    {#each wheel.handles as handle (handle.id)}
        {@const isChosen = wheel.isChosen(handle.index)}
        <div
            class="color-wheel-handle"
            style:z-index={isChosen ? 1 : 0}
            {@attach (element) => wheel.followHandle(element, () => handle.color)}
            transition:Presence.transition={{
                pose: { scale: metrics.handleEntranceScale, opacity: 0 },
                timing: wheel.pop,
            }}
        >
            <span
                role="slider"
                tabindex={0}
                aria-label={wheel.label(handle.index)}
                aria-valuemin={0}
                aria-valuemax={360}
                aria-valuenow={wheel.hue(handle.color)}
                class={wheel.dotClass(isChosen)}
                style:background={BrandColorStyle.css(handle.color)}
                onkeydown={(event) => wheel.key(handle.index, event)}
                onfocusin={() => wheel.choose(handle.index)}
            ></span>
        </div>
    {/each}
</div>
