<svelte:options namespace="svg" />

<script lang="ts">
    import type { FillDefinitionView } from "./FillDefinitionView";

    /** The SVG definition a gradient fill's paint names (`SvgFillPaint`), drawn inside an SVG's `<defs>`. */
    let { definition }: { definition: FillDefinitionView } = $props();
</script>

<definition.component {...definition.props} />
