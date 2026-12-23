<script lang="ts">
    import darkIcon from "./ohm-dark.png";
    import lightIcon from "./ohm-light.png";

    let { size }: { size: number } = $props();
</script>

<picture>
    <source media="(prefers-color-scheme: dark)" srcset={darkIcon} />
    <img src={lightIcon} width={size} height={size} alt="" />
</picture>

<style>
    picture,
    img {
        display: block;
        flex: none;
    }
</style>
