<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import AppIcon from "../shell/AppIcon.svelte";

    /** About's app identity row, which the core leaves to the platform (`SettingsSurface.appIdentity`). */
    let { row, version }: { row: SettingsRow; version: string } = $props();
</script>

<div class="settings-row settings-about">
    <AppIcon size={56} />
    <div>
        <div class="settings-about-name">{row.title}</div>
        <div class="settings-about-version">Version {version}</div>
    </div>
</div>
