<script lang="ts">
    import { untrack } from "svelte";

    import { type FilterLists, SettingsItem } from "@ohm/contracts";

    import type { Session } from "../../Session";
    import { Group, Row, Switch } from "../controls";
    import { FilterListsModel } from "../FilterListsModel";

    let { session, lists, title }: { session: Session; lists: FilterLists; title?: string } = $props();

    const model = new FilterListsModel(untrack(() => session));
</script>

<Group {title}>
    <Row title={SettingsItem.contentBlocking.title}>
        <Switch checked={lists.isOn} onChange={(isOn) => model.setBlocking(isOn)} />
    </Row>
</Group>
