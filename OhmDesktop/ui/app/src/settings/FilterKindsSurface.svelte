<script lang="ts">
    import { SettingsLabel, type SettingsRow } from "@ohm/contracts";

    import { Row, Switch } from "./controls";
    import type { FilterListsModel } from "./FilterListsModel";

    /** A switch for each kind of thing the filter lists keep off a page. */
    let { row, lists }: { row: SettingsRow; lists: FilterListsModel } = $props();
</script>

{#each lists.kinds as state (state.kind.name)}
    <Row title={state.kind.title} subtitle={state.isCustomized ? SettingsLabel.customized.text : undefined}>
        <Switch
            checked={state.isOn}
            disabled={!row.isEnabled}
            onChange={(isOn) => lists.toggleKind(state.kind, isOn)}
        />
    </Row>
{/each}
