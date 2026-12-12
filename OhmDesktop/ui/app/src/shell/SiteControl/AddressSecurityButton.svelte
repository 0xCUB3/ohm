<script lang="ts">
    import type { SiteConnectionReading } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import { GlyphReplacement } from "../../palette/CommandPalette/GlyphReplacement";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import { ChromeButtonPress } from "../ChromeButtonPress";

    /** The leading address control reads the same connection as Site Controls. */
    let {
        connection,
        onReview,
    }: {
        connection: SiteConnectionReading;
        onReview: () => void;
    } = $props();
</script>

<button
    type="button"
    class={["address-security", connection.isHazardous && "insecure"]}
    disabled={!connection.reviewTitle}
    aria-label={connection.addressTitle}
    title={connection.addressTitle}
    onclick={onReview}
    {@attach ChromeButtonPress.surface}
>
    {#key connection.addressSymbol}
        <span transition:GlyphReplacement.show aria-hidden="true">
            <SymbolIcon name={connection.addressSymbol} size={glyphs.addressSecurity.size} />
        </span>
    {/key}
</button>

<style>
    span {
        display: grid;
        grid-area: 1 / 1;
    }
</style>
