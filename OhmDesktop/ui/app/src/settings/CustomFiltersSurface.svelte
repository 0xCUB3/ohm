<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsRow } from "@ohm/contracts";

    import type { Session } from "../Session";
    import { Button } from "./controls";
    import { CustomFiltersModel } from "./CustomFiltersModel.svelte";

    /** The person's own filter rules editor (`SettingsSurface.customFilters`), as the Mac's BrowserCustomFiltersSettingsSection. */
    let { row, session }: { row: SettingsRow; session: Session } = $props();

    const filters = new CustomFiltersModel(untrack(() => session));
    const typing = { autocorrect: "off" };
</script>

<div class="settings-row settings-editor-row">
    <textarea
        class="settings-filter-editor"
        aria-label={row.title}
        disabled={!row.isEnabled}
        spellcheck={false}
        autocapitalize="off"
        {...typing}
        value={filters.text}
        placeholder={filters.placeholder}
        oninput={(event) => filters.edit(event.currentTarget.value)}
        onkeydown={(event) => filters.onKeyDown(event)}></textarea>
</div>
<div class="settings-row settings-actions-row">
    <span class="settings-actions-status">{filters.saveError}</span>
    <span class="settings-buttons">
        <Button disabled={!row.isEnabled || !filters.isDirty} onClick={() => filters.revert()}>
            {filters.revertTitle}
        </Button>
        <Button disabled={!row.isEnabled || !filters.isDirty} onClick={() => void filters.save()}>
            {filters.saveTitle}
        </Button>
    </span>
</div>
