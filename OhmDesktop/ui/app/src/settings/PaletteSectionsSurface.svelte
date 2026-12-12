<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import { Row, Switch } from "./controls";
    import type { PaletteSections } from "./PaletteSections";

    /** The palette's sections, which the core leaves to the platform (`SettingsSurface.paletteSections`), inside the Sections group. */
    let { sections }: { row: SettingsRow; sections: PaletteSections } = $props();
</script>

{#each sections.choices as choice (choice.source.name)}
    <Row title={choice.source.title}>
        <span class="settings-order">
            <button
                type="button"
                aria-label={sections.moveUpTitle}
                disabled={!sections.canMove(choice, -1)}
                onclick={() => sections.move(choice, -1)}
            >
                <SymbolIcon name="chevron.up" size={11} />
            </button>
            <button
                type="button"
                aria-label={sections.moveDownTitle}
                disabled={!sections.canMove(choice, 1)}
                onclick={() => sections.move(choice, 1)}
            >
                <SymbolIcon name="chevron.down" size={11} />
            </button>
        </span>
        <span class="settings-select compact">
            <select
                aria-label={sections.limitLabel(choice)}
                value={sections.limitOf(choice)}
                onchange={(event) => sections.pickLimit(choice, event.currentTarget)}
            >
                {#each sections.limits as limit (limit)}
                    <option value={limit}>{sections.limitTitle(limit)}</option>
                {/each}
            </select>
            <SymbolIcon name="chevron.up.chevron.down" size={11} class="settings-select-glyph" />
        </span>
        <Switch
            label={choice.source.title}
            checked={choice.isEnabled}
            onChange={(isOffered) => sections.offer(choice, isOffered)}
        />
    </Row>
{/each}
