<svelte:options namespace="svg" />

<script lang="ts">
    import type { AngularFillGeometry } from "./SvgFillPaint";

    /** An angular fill's wedges round the middle of its box, as `SvgFillPaint` lays them out. */
    let { definition }: { definition: AngularFillGeometry } = $props();

    const box = $derived(definition.box);
</script>

<pattern id={definition.id} patternUnits="userSpaceOnUse" x={box.x} y={box.y} width={box.width} height={box.height}>
    <g transform={`translate(${-box.x} ${-box.y})`}>
        {#each definition.wedges as wedge, index (index)}
            <polygon points={wedge.points} fill={wedge.fill} />
        {/each}
    </g>
</pattern>
