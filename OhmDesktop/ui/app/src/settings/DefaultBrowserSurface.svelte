<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import type { DefaultBrowserCheck } from "./DefaultBrowserCheck.svelte";
    import DefaultBrowserRow from "./DefaultBrowserRow.svelte";

    /** General's default browser row, which the core leaves to the platform (`SettingsSurface.defaultBrowser`). */
    let { row, check }: { row: SettingsRow; check: DefaultBrowserCheck } = $props();
</script>

<DefaultBrowserRow {check} title={row.title} />
