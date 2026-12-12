<script lang="ts">
    import { GrainDrawing, type GrainSize } from "./GrainDrawing.svelte";

    const props: GrainSize & { opacity: number } = $props();
    const drawing = new GrainDrawing({
        get current() {
            return props;
        },
    });
</script>

<canvas
    bind:this={drawing.canvas}
    class="space-banner-grain"
    style:width="{props.width}px"
    style:height="{props.height}px"
    style:opacity={props.opacity}
></canvas>
