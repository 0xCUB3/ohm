<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import type { ReleasePages } from "../updates/ReleasePages";
    import SoftwareUpdateGroup from "./SoftwareUpdateGroup.svelte";

    /** About's software updates rows, which the core leaves to the platform (`SettingsSurface.softwareUpdates`). */
    let { row: _row, releasePages }: { row: SettingsRow; releasePages: ReleasePages } = $props();
</script>

<SoftwareUpdateGroup {releasePages} />
