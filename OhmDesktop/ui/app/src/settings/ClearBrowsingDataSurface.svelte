<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow, SpaceState } from "@ohm/contracts";

    import type { Session } from "../Session";
    import type { MenuLayer } from "../shell/ContextMenu/MenuLayer.svelte";
    import SymbolIcon from "../SymbolIcon.svelte";
    import { BrowsingDataClearing } from "./BrowsingDataClearing.svelte";
    import { Button, Row, Switch } from "./controls";

    /** Clearing what a Space browsed (`SettingsSurface.clearBrowsingData`), as the Mac's BrowserClearBrowsingDataSection. */
    let {
        row,
        session,
        layer,
        spaceOf,
    }: { row: SettingsRow; session: Session; layer: MenuLayer; spaceOf: () => SpaceState } = $props();

    const id = $props.id();
    const clearing = new BrowsingDataClearing(
        untrack(() => session),
        untrack(() => layer),
        untrack(() => spaceOf),
    );
</script>

<Row title={clearing.rangeTitle} htmlFor={id}>
    <span class="settings-select">
        <button
            {id}
            type="button"
            class="settings-select-trigger"
            aria-label={clearing.rangeTitle}
            aria-haspopup="menu"
            aria-expanded={clearing.isMenuOpen}
            disabled={!row.isEnabled}
            onclick={(event) => void clearing.presentRanges(event.currentTarget)}
        >
            <span class="settings-select-title">{clearing.range.title}</span>
        </button>
        <SymbolIcon name="chevron.up.chevron.down" size={11} class="settings-select-glyph" />
    </span>
</Row>
{#each clearing.allCategories as category (category.name)}
    <Row title={category.title} subtitle={category.detail ?? undefined}>
        <Switch
            checked={clearing.includes(category)}
            disabled={!row.isEnabled}
            onChange={(on) => clearing.include(category, on)}
        />
    </Row>
{/each}
<div class="settings-row settings-actions-row">
    <span
        class="settings-actions-status"
        style:opacity={clearing.showsOutcome ? 1 : 0}
        aria-hidden={!clearing.showsOutcome}
    >
        <SymbolIcon name={clearing.outcome.symbol} size={11} />
        {clearing.outcome.text}
    </span>
    <Button destructive disabled={!clearing.canClear || !row.isEnabled} onClick={() => void clearing.ask()}>
        {clearing.clearTitle}
    </Button>
</div>
