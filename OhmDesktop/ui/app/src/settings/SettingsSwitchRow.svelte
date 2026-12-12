<script lang="ts">
    import type { SettingsRow, SettingsSwitchControl } from "@ohm/contracts";

    import { Switch } from "./controls";
    import type { SettingsPageModel } from "./SettingsPageModel.svelte";
    import SettingsRowFrame from "./SettingsRowFrame.svelte";

    /** A row whose value is on or off (`SettingsSwitchControl`), which Settings always draws as a switch. */
    let { row, control, page }: { row: SettingsRow; control: SettingsSwitchControl; page: SettingsPageModel } =
        $props();

    const id = $props.id();
</script>

<SettingsRowFrame {row} {page} htmlFor={id}>
    <Switch {id} checked={control.isOn} disabled={!row.isEnabled} onChange={() => page.commit(control.toggle)} />
</SettingsRowFrame>
