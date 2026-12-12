<script lang="ts">
    import { GrainTile } from "./GrainTile";

    /** Grain laid over what is behind it in soft light, as OhmGrain draws it. */
    let { density, opacity }: { density: number; opacity: number } = $props();

    const tile = $derived(GrainTile.of(density));
</script>

<span
    class="setup-grain"
    aria-hidden="true"
    style:background-image="url({tile.url})"
    style:background-size="{GrainTile.side}px {GrainTile.side}px"
    style:opacity
></span>
