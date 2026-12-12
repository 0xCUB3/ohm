<script lang="ts">
    import { untrack } from "svelte";

    import { type FilterLists, SettingsItem, SettingsLabel } from "@ohm/contracts";

    import type { Session } from "../../Session";
    import { Group, Row, Segmented } from "../controls";
    import { AdBlockingLevel } from "./AdBlockingLevel";

    let { session, lists, title }: { session: Session; lists: FilterLists; title?: string } = $props();

    const model = new AdBlockingLevel(untrack(() => session));
    const blocking = SettingsItem.contentBlockingLevel.title;
</script>

<Group {title} footer={lists.level.summary}>
    <Row title={blocking} onReset={lists.isCustomized ? () => model.choose(lists.level) : null}>
        <span class="settings-customized" style:opacity={lists.isCustomized ? 1 : 0} aria-hidden="true">
            {SettingsLabel.customized.text}
        </span>
        <Segmented
            label={blocking}
            value={lists.level}
            onChange={(level) => model.choose(level)}
            choices={AdBlockingLevel.choices}
        />
    </Row>
</Group>
