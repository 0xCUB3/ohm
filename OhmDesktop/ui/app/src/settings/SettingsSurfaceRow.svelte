<script lang="ts">
    import type { SettingsRow, SettingsSurfaceControl } from "@ohm/contracts";

    import type { SettingsPageModel } from "./SettingsPageModel.svelte";

    /** A row the platform draws by hand (`SettingsSurfaceControl`), by the component its surface takes. */
    let { row, control, page }: { row: SettingsRow; control: SettingsSurfaceControl; page: SettingsPageModel } =
        $props();

    const view = $derived(page.surfaces.of(control.surface));
</script>

<view.component {row} {...view.props} />
