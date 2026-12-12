<script lang="ts">
    import { untrack } from "svelte";

    import { Presence } from "../../animation/Presence";
    import { SurfaceFocus } from "../SurfaceFocus";
    import { PopoverModel, type PopoverProps } from "./PopoverModel.svelte";
    import { PopoverSide } from "./PopoverSide";

    const props: PopoverProps = $props();
    const model = new PopoverModel(untrack(() => props));
    const arrow = $derived(model.arrow);
</script>

<div
    bind:this={model.panel}
    class={["ohm-popover", props.className]}
    role="dialog"
    tabindex="-1"
    {@attach SurfaceFocus.hold(false)}
    aria-label={props.label}
    style:left="{model.place.left}px"
    style:top="{model.place.top}px"
    style:transform-origin={arrow?.origin}
    transition:Presence.surface|global={model.presence}
    {@attach model.mount}
>
    {#if arrow}
        <svg
            class="ohm-popover-arrow"
            width={PopoverSide.arrowWidth}
            height="11"
            viewBox="0 0 28 11"
            style:left={arrow.left}
            style:top={arrow.top}
            style:bottom={arrow.bottom}
            style:transform={arrow.transform}
            aria-hidden="true"
        >
            <path
                d="M0 11c4 0 6.5-1.6 8.6-3.7l3.6-3.6a2.5 2.5 0 0 1 3.6 0l3.6 3.6C21.5 9.4 24 11 28 11z"
                fill="currentColor"
            />
        </svg>
    {/if}
    <div class="ohm-popover-content">
        {@render props.children?.()}
    </div>
</div>
