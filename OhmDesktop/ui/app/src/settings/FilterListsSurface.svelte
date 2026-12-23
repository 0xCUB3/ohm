<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import { Row, Switch } from "./controls";
    import type { FilterListsModel } from "./FilterListsModel";

    /** The built-in filter lists by group, each with its switch and what its last update ran into. */
    let { row, lists }: { row: SettingsRow; lists: FilterListsModel } = $props();
</script>

{#each lists.groups as group (group.name)}
    <h3 class="filter-group">{group.title}</h3>
    {#each lists.statesIn(group) as state (state.list.name)}
        <Row title={state.list.title} subtitle={lists.noteFor(state)}>
            <Switch
                checked={state.isOn}
                disabled={!row.isEnabled}
                onChange={(isOn) => lists.toggle(state.list, isOn)}
            />
        </Row>
    {/each}
{/each}

<style>
    .filter-group {
        margin: 12px 0 4px;
        font-size: inherit;
        font-weight: 600;
    }
</style>
