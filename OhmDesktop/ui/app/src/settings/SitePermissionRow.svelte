<script lang="ts">
    import type { SitePermissionRecordState } from "@ohm/contracts";

    import SymbolIcon from "../SymbolIcon.svelte";
    import type { SavedSitePermissions } from "./SavedSitePermissions.svelte";

    /** BrowserSitePermissionRecordRow: the site, what it may use, and the core's menu of the choice. */
    let {
        record,
        permissions,
        disabled,
    }: { record: SitePermissionRecordState; permissions: SavedSitePermissions; disabled: boolean } = $props();
</script>

<div class="settings-row settings-permission-row">
    <span class="settings-permission-symbol" aria-hidden="true">
        <SymbolIcon name={record.permission.symbol} size={15} />
    </span>
    <div class="settings-row-text">
        <span class="settings-row-title settings-truncates">{record.siteName}</span>
        <span class="settings-row-subtitle settings-truncates">{permissions.coverage(record)}</span>
    </div>
    <button
        type="button"
        class="settings-menu-button"
        aria-label={permissions.menuName(record)}
        {disabled}
        onclick={(event) => permissions.openMenu(record, event.currentTarget)}
    >
        {record.decision.title}
        <SymbolIcon name="chevron.up.chevron.down" size={9} />
    </button>
</div>
