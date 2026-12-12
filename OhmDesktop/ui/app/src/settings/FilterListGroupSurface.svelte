<script lang="ts">
    import type { FilterListGroup, SettingsRow } from "@ohm/contracts";

    import { Row, Switch } from "./controls";
    import type { FilterListsModel } from "./FilterListsModel";

    /** Built-in filter lists for one group (`FilterListGroup`), as the Mac's BrowserFilterListsSettingsSection. */
    let { row, lists, group }: { row: SettingsRow; lists: FilterListsModel; group: FilterListGroup } = $props();
</script>

{#each lists.statesIn(group) as state (state.list.name)}
    <Row title={state.list.title} subtitle={lists.noteFor(state)}>
        <Switch checked={state.isOn} disabled={!row.isEnabled} onChange={(isOn) => lists.toggle(state.list, isOn)} />
    </Row>
{/each}
