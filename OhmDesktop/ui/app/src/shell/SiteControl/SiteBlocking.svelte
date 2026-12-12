<script lang="ts">
    import type { SiteBlockingReading, SiteControlPageLink } from "@ohm/contracts";
    import { glyphs } from "@ohm/design";

    import { Switch } from "../../settings/controls";
    import SymbolIcon from "../../SymbolIcon.svelte";
    import type { SiteControlPanelModel } from "./SiteControlPanelModel.svelte";

    /** The Settings switch and labels the core prepared for the document. */
    let {
        reading,
        detail,
        link,
        panel,
        onToggle,
    }: {
        reading: SiteBlockingReading;
        detail?: string;
        link?: SiteControlPageLink;
        panel: SiteControlPanelModel;
        onToggle: () => void;
    } = $props();
</script>

<div class="site-blocking">
    {#if link}
        <button
            type="button"
            class="site-permission-label opens"
            data-site-page={link.title.name}
            onclick={() => panel.open(link)}
        >
            <SymbolIcon name={link.symbol} role={glyphs.row} />
            <span class="words">
                {link.title.text}{#if detail}<small>{detail}</small>{/if}
            </span>
            <SymbolIcon name="chevron.right" role={glyphs.badge} />
        </button>
    {:else}
        <span class="site-permission-label">
            <SymbolIcon name="shield" role={glyphs.row} />
            <span class="words">
                {reading.title}{#if detail}<small>{detail}</small>{/if}
            </span>
        </span>
    {/if}
    <Switch
        checked={reading.switch.isOn}
        label={reading.accessibilityTitle}
        title={reading.accessibilityTitle}
        classes="site-blocking-switch"
        knobClass="site-blocking-knob"
        onChange={onToggle}
    />
</div>

<style>
    .opens {
        flex: 1;
        align-self: stretch;
        min-height: var(--ohm-layout-site-controls-row-height);
        padding-inline: var(--ohm-space-extraSmall);
        border-radius: var(--ohm-radius-compact);
    }

    .words {
        display: grid;
        min-width: 0;
        text-align: start;
    }

    small {
        color: var(--prompt-ink-secondary);
        font: var(--ohm-type-metadata);
        overflow: hidden;
        white-space: nowrap;
        text-overflow: ellipsis;
    }

    .opens:hover {
        background: var(--site-tile-hover);
    }
</style>
