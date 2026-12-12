<script lang="ts">
    import type { SettingsRow } from "@ohm/contracts";

    import { Button } from "./controls";
    import type { SpaceDownloadFolder } from "./SpaceDownloadFolder";

    /**
     * Where a Space's downloads land (`SettingsSurface.downloadLocation`), as the Mac's
     * BrowserSpaceDownloadsSection lays out its location rows: the folder's name beside the row's
     * title, then Choose Folder… and Use Downloads side by side.
     */
    let { row, location }: { row: SettingsRow; location: SpaceDownloadFolder } = $props();
</script>

<div class="settings-row" data-testid={row.item.accessibilityIdentifier ?? undefined}>
    <div class="settings-row-text">
        <span class="settings-row-title">{row.title}</span>
    </div>
    <span class="settings-row-note shown">{location.folderName}</span>
</div>
<div class="settings-row">
    <div class="settings-row-control">
        <Button disabled={!row.isEnabled || !location.canChoose} onClick={() => void location.choose()}>
            {location.chooseTitle}
        </Button>
        <Button disabled={!row.isEnabled || !location.usesOwnFolder} onClick={() => location.useDownloads()}>
            {location.resetTitle}
        </Button>
    </div>
</div>
