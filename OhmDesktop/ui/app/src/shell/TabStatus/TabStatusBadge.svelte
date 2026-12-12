<script lang="ts">
    import { glyphs } from "@ohm/design";

    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { TabStatusPresentation } from "./TabStatusPresentation.svelte";

    /**
     * The badge a tab wears for the first status its page is in, as the Mac's
     * `BrowserTabStatusBadge`: a disc in the status's tint carrying its symbol,
     * pressed like a button. A row hangs it off the favicon's corner or puts
     * it in the favicon's place; a pinned tile puts it in its own corner.
     */
    let { status, onTile = false }: { status: TabStatusPresentation; onTile?: boolean } = $props();
</script>

{#if status.mark}
    <button
        type="button"
        tabindex="-1"
        data-roving-action
        class={["tab-status-badge", onTile && "on-tile", status.replacesIcon && "replaces-icon"]}
        style:--status-tint={status.mark.tint}
        title={status.mark.title}
        aria-label={status.mark.action.title}
        data-testid="tab-status-badge"
        onpointerdown={(event) => status.hold(event)}
        onkeydown={(event) => status.keyDown(event)}
        onclick={(event) => status.press(event)}
    >
        <SymbolIcon name={status.mark.symbol} role={glyphs.tabStatusMark} />
    </button>
{/if}

<style>
    .tab-status-badge.tab-status-badge {
        position: absolute;
        z-index: 2;
        display: grid;
        place-items: center;
        width: calc(13px * var(--tab-content-scale, 1));
        height: calc(13px * var(--tab-content-scale, 1));
        border-radius: 50%;
        border: 0;
        padding: 0;
        background: var(--status-tint);
        color: rgb(255 255 255);
        box-shadow: 0 0 0 1.5px var(--sidebar-glass, transparent);
        cursor: default;
        -webkit-app-region: no-drag;
    }

    .tab-status-badge::before {
        content: "";
        position: absolute;
        inset: -3px;
    }

    .tab-status-badge:hover {
        filter: brightness(1.12);
    }

    .tab-status-badge:active {
        filter: brightness(0.9);
    }

    /* Off the favicon's bottom trailing corner, where an engine badge would sit. */
    .tab-status-badge:not(.on-tile, .replaces-icon) {
        --diameter: calc(13px * var(--tab-content-scale, 1));
        inset-inline-start: calc(9px + var(--row-indent, 0px) + var(--status-icon-size, 16px) - var(--diameter) + 2px);
        top: calc(50% + var(--status-icon-size, 16px) / 2 - var(--diameter) + 2px);
    }

    /* In the favicon's place. */
    .tab-status-badge.replaces-icon:not(.on-tile) {
        inset-inline-start: calc(9px + var(--row-indent, 0px));
        top: calc(50% - var(--status-icon-size, 16px) / 2);
        width: var(--status-icon-size, 16px);
        height: var(--status-icon-size, 16px);
    }

    /* The tile's own bottom trailing corner, clear of the favicon people press to open the tab. */
    .tab-status-badge.on-tile {
        inset-inline-end: 6px;
        bottom: 6px;
    }

    .tab-status-badge.on-tile.replaces-icon {
        inset: 50% auto auto 50%;
        width: calc(19px * var(--tab-content-scale, 1));
        height: calc(19px * var(--tab-content-scale, 1));
        transform: translate(-50%, -50%);
    }
</style>
