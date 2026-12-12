<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import { Row } from "./controls";
    import type { SavedSitePermissions } from "./SavedSitePermissions.svelte";
    import SitePermissionRow from "./SitePermissionRow.svelte";

    /** A Space's saved site choices (`SettingsSurface.savedSitePermissions`), as the Mac's BrowserSavedSitePermissionSection. */
    let { row, permissions }: { row: SettingsRow; permissions: SavedSitePermissions } = $props();
</script>

{#each permissions.records as record (record.id)}
    <SitePermissionRow {record} {permissions} disabled={!row.isEnabled} />
{:else}
    <Row>{#snippet title()}<span class="settings-secondary-text">{permissions.emptyNotice}</span>{/snippet}</Row>
{/each}
