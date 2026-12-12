<script lang="ts">
    import type { DrawnFill } from "@ohm/contracts";

    import FillDot from "./FillDot.svelte";

    /** OhmColorWell: a 30-point circle of the fill in a ring, which opens its color popover below it. */
    let {
        title,
        fill,
        selected,
        onToggle,
    }: {
        title: string;
        fill: DrawnFill | null;
        selected: boolean;
        onToggle: (element: HTMLElement) => void;
    } = $props();
</script>

<button
    type="button"
    class={["color-well", selected && "selected"]}
    {title}
    aria-label={title}
    {...{ "aria-description": fill?.label.title }}
    aria-expanded={selected}
    aria-haspopup="dialog"
    onclick={(event) => onToggle(event.currentTarget)}
>
    {#if fill}<FillDot {fill} size={30} line />{/if}
</button>
