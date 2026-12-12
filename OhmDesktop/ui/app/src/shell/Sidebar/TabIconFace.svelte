<script lang="ts">
    import ohmIcon from "../../../../../../OhmShared/Resources/AppIconPreviews.xcassets/OhmPreview.imageset/icon.png";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { TabIconFaceModel } from "./TabIconFaceModel.svelte";

    /**
     * A tab's icon, or its symbol while it has none. A site without an icon of
     * its own wears the engine's grey globe, as the Mac's tabs do.
     */
    let {
        icon,
        symbol,
        guide = false,
        size,
        hidden = false,
    }: { icon: string | null; symbol: string; guide?: boolean; size: number; hidden?: boolean } = $props();

    const model = new TabIconFaceModel({
        get icon() {
            return icon;
        },
        get symbol() {
            return symbol;
        },
        get guide() {
            return guide;
        },
        get replaced() {
            return hidden;
        },
    });
</script>

{#if model.emoji}
    <span
        class="{model.imageClass} tab-emoji"
        style:width="{size}px"
        style:height="{size}px"
        style:font-size="{size * 0.85}px"
        aria-hidden="true"
    >
        {model.emoji}
    </span>
{/if}
{#if model.showsGuide}
    <img class={model.imageClass} src={ohmIcon} width={size} height={size} style:--favicon-size="{size}px" alt="" />
{/if}
{#if model.faviconUrl}
    <img
        class={model.imageClass}
        src={model.faviconUrl}
        style:--favicon-size="{size}px"
        width={size}
        height={size}
        alt=""
        onerror={() => model.markFailed()}
    />
{/if}
{#if model.showsSymbol}
    <SymbolIcon name={symbol} {size} class={model.symbolClass} />
{/if}
