<script lang="ts">
    import darkIcon from "../../../../../OhmShared/Resources/AppIconPreviews.xcassets/OhmDockDark.imageset/icon.png";
    import lightIcon from "../../../../../OhmShared/Resources/AppIconPreviews.xcassets/OhmDockLight.imageset/icon.png";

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
