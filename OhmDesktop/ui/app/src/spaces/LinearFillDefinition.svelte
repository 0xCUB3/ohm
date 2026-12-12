<svelte:options namespace="svg" />

<script lang="ts">
    import type { LinearFillGeometry } from "./SvgFillPaint";

    /** A linear fill's gradient between its two points, as `SvgFillPaint` lays it out. */
    let { definition }: { definition: LinearFillGeometry } = $props();
</script>

<linearGradient
    id={definition.id}
    gradientUnits="userSpaceOnUse"
    x1={definition.x1}
    y1={definition.y1}
    x2={definition.x2}
    y2={definition.y2}
>
    {#each definition.stops as stop, index (index)}
        <stop offset={stop.offset} stop-color={stop.color} />
    {/each}
</linearGradient>
