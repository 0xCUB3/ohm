<script lang="ts">
    import { type SpaceBranding, SpaceIconStyleKinds, type SpacePaint, SpaceWell } from "@ohm/contracts";

    import { BrandColorStyle } from "../../appearance/BrandColorStyle";
    import { EmojiIcon } from "../../appearance/EmojiIcon";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import SpaceOhmIcon from "./SpaceOhmIcon.svelte";

    /**
     * BrowserSpaceIdentityIcon: the ohm, or the symbol at 56% of the icon in
     * the middle of the Accent, or the emoji at 68%, in the colors the core
     * draws the look in (`paint`).
     */
    let {
        symbol,
        branding,
        paint,
        size,
    }: { symbol: string; branding: SpaceBranding; paint: SpacePaint; size: number } = $props();

    const emoji = $derived(EmojiIcon.emojiOf(symbol));
    const accent = $derived(paint.wells[SpaceWell.accent.slot]);
</script>

{#if branding.iconStyle.kind === SpaceIconStyleKinds.LayeredOhm}
    <SpaceOhmIcon {branding} {paint} {size} />
{:else if emoji}
    <span
        class="space-identity-emoji"
        aria-hidden="true"
        style:width="{size}px"
        style:height="{size}px"
        style:font-size="{size * 0.68}px"
    >
        {emoji}
    </span>
{:else}
    <span
        class="space-identity-symbol"
        style:width="{size}px"
        style:height="{size}px"
        style:color={BrandColorStyle.css(accent.middle)}
    >
        <SymbolIcon name={symbol} size={size * 0.56} strokeWidth={2.25} />
    </span>
{/if}
