<script lang="ts">
    import type { Snippet } from "svelte";

    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";

    let {
        title,
        symbol,
        subtitle,
        value,
        page,
        inactive = false,
        onClick,
        trailing,
    }: {
        title: string;
        symbol: string;
        subtitle?: string | null;
        value?: string | null;
        page?: string;
        inactive?: boolean;
        onClick?: () => void;
        trailing?: Snippet;
    } = $props();
</script>

{#snippet face()}
    <SymbolIcon name={symbol} role={glyphs.row} />
    <span class="words">
        <span>{title}</span>
        {#if subtitle}<small>{subtitle}</small>{/if}
    </span>
    {#if value}<span class="value">{value}</span>{/if}
    {#if page}<SymbolIcon name="chevron.right" role={glyphs.badge} />{/if}
{/snippet}

{#if onClick}
    <button type="button" class="row" data-site-page={page} disabled={inactive} onclick={onClick}>
        {@render face()}
    </button>
{:else}
    <div class="row">
        {@render face()}
        {@render trailing?.()}
    </div>
{/if}

<style>
    .row {
        display: flex;
        align-items: center;
        gap: var(--ohm-space-small);
        min-height: var(--ohm-layout-site-controls-row-height);
        min-width: 0;
        width: 100%;
        padding: var(--ohm-space-extraExtraSmall) var(--ohm-space-extraSmall);
        border-radius: var(--ohm-radius-compact);
        text-align: start;
        font: var(--ohm-type-note);
    }

    button.row:hover:enabled {
        background: var(--site-tile-hover);
    }

    button.row:disabled {
        opacity: var(--ohm-opacity-disabled);
    }

    .words {
        display: flex;
        flex-direction: column;
        flex: 1;
        min-width: 0;
        overflow-wrap: anywhere;
    }

    small,
    .value {
        color: var(--prompt-ink-secondary);
        font: var(--ohm-type-metadata);
    }

    .value {
        text-align: end;
    }
</style>
