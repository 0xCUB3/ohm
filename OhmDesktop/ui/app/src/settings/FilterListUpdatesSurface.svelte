<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow } from "@ohm/contracts";

    import type { Session } from "../Session";
    import { Button, Row } from "./controls";
    import { FilterListUpdatesModel } from "./FilterListUpdatesModel.svelte";

    /** When filter lists were last updated and the Update Now button (`SettingsSurface.filterListUpdates`). */
    let { row, session }: { row: SettingsRow; session: Session } = $props();

    const updates = new FilterListUpdatesModel(untrack(() => session));
</script>

<Row title={row.title} testId={row.item.accessibilityIdentifier}>
    <span class="settings-secondary-text">{updates.updatedText}</span>
    <Button disabled={!row.isEnabled || updates.isUpdating} onClick={() => void updates.updateNow()}>
        {updates.updateNowTitle}
    </Button>
</Row>
