<script lang="ts">
    import { untrack } from "svelte";

    import type { SettingsMenuControl, SettingsRow } from "@ohm/contracts";

    import { Select } from "./controls";
    import { SettingsMenuChoice } from "./SettingsMenuChoice.svelte";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";
    import SettingsRowFrame from "./SettingsRowFrame.svelte";

    /** A row that chooses one of several options from a menu (`SettingsMenuControl`). */
    let { row, control, page }: { row: SettingsRow; control: SettingsMenuControl; page: SettingsPageModel } = $props();

    const id = $props.id();
    const menu = new SettingsMenuChoice(untrack(() => page));
</script>

<SettingsRowFrame {row} {page} htmlFor={id}>
    <Select {id} label={row.title} {control} {menu} disabled={!row.isEnabled} />
</SettingsRowFrame>
