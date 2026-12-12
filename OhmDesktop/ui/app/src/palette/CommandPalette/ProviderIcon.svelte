<script lang="ts">
    import type { SearchProvider } from "@ohm/contracts";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import { ProviderLogos } from "./ProviderLogos";

    /** A provider's logo where it has one, as the Mac's BrowserSearchProviderIcon draws it, else its kind's glyph on its paper plate. */
    let { provider, size = 14 }: { provider: SearchProvider; size?: number } = $props();

    const logo = $derived(ProviderLogos.bundled.of(provider));
</script>

{#if logo}
    <img class="palette-provider-logo" src={logo} width={size} height={size} alt="" />
{:else}
    <span class="palette-provider-icon" style:width="{size + 6}px" style:height="{size + 6}px">
        <SymbolIcon name={provider.kind.symbol} size={Math.round(size * 0.65)} />
    </span>
{/if}
