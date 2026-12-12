<svelte:options namespace="svg" />

<script lang="ts">
    import type { RadialFillGeometry } from "./SvgFillPaint";

    /** A radial fill's gradient out from the middle, as `SvgFillPaint` lays it out. */
    let { definition }: { definition: RadialFillGeometry } = $props();
</script>

<radialGradient
    id={definition.id}
    gradientUnits="userSpaceOnUse"
    cx={definition.cx}
    cy={definition.cy}
    r={definition.r}
    gradientTransform={definition.transform}
>
    {#each definition.stops as stop, index (index)}
        <stop offset={stop.offset} stop-color={stop.color} />
    {/each}
</radialGradient>
